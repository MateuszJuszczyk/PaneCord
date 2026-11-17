//! Bounded SQLite cache for the account projection, navigation and recent messages.
//!
//! The cache is deliberately small and best-effort: callers may ignore write errors.
//! It never stores credentials. Snapshots are opaque JSON strings produced by the
//! bridge; messages are individual `pc_model::Message` payloads.
use rusqlite::{Connection, OptionalExtension, params};
use std::{
    path::{Path, PathBuf},
    sync::Mutex,
    time::{SystemTime, UNIX_EPOCH},
};

pub const SCHEMA_VERSION: i64 = 1;
pub const MAX_SNAPSHOT_BYTES: usize = 8 * 1024 * 1024;
pub const MAX_MESSAGE_BYTES: usize = 64 * 1024;
pub const MAX_MESSAGES_PER_CHANNEL: usize = 1_500;
pub const MAX_CHANNELS: usize = 16;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("sqlite: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("snapshot exceeds the cache limit")]
    SnapshotTooLarge,
    #[error("message exceeds the cache limit")]
    MessageTooLarge,
}

pub struct CacheStore {
    conn: Mutex<Connection>,
    path: PathBuf,
}

impl CacheStore {
    /// Opens or creates the cache in `dir`. The directory is created when missing.
    pub fn open(dir: &str) -> Result<Self, Error> {
        std::fs::create_dir_all(dir)?;
        let path = Path::new(dir).join("panecord-cache-v1.sqlite3");
        let mut conn = Connection::open(&path)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        migrate(&mut conn)?;
        Ok(Self {
            conn: Mutex::new(conn),
            path,
        })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn schema_version(&self) -> i64 {
        self.conn
            .lock()
            .ok()
            .and_then(|conn| {
                conn.query_row("PRAGMA user_version", [], |row| row.get(0))
                    .ok()
            })
            .unwrap_or(0)
    }

    pub fn get_snapshot(&self, key: &str) -> Option<String> {
        let conn = self.conn.lock().ok()?;
        conn.query_row(
            "SELECT value FROM snapshots WHERE key = ?1",
            params![key],
            |row| row.get(0),
        )
        .optional()
        .ok()
        .flatten()
    }

    pub fn put_snapshot(&self, key: &str, value: &str) -> Result<(), Error> {
        if value.len() > MAX_SNAPSHOT_BYTES {
            return Err(Error::SnapshotTooLarge);
        }
        let conn = self.conn.lock().map_err(|_| Error::SnapshotTooLarge)?;
        conn.execute(
            "INSERT INTO snapshots(key, value, updated_at) VALUES(?1, ?2, ?3)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at",
            params![key, value, now()],
        )?;
        Ok(())
    }

    pub fn account_hash(&self) -> Option<String> {
        let conn = self.conn.lock().ok()?;
        conn.query_row(
            "SELECT value FROM meta WHERE key = 'account_hash'",
            [],
            |row| row.get(0),
        )
        .optional()
        .ok()
        .flatten()
    }

    pub fn set_account_hash(&self, hash: &str) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::SnapshotTooLarge)?;
        conn.execute(
            "INSERT INTO meta(key, value) VALUES('account_hash', ?1)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![hash],
        )?;
        Ok(())
    }

    /// Best-effort upsert of one message. Oversized payloads are skipped.
    pub fn upsert_message(&self, channel: u64, id: u64, payload: &str) -> Result<(), Error> {
        if payload.len() > MAX_MESSAGE_BYTES {
            return Ok(());
        }
        let conn = self.conn.lock().map_err(|_| Error::SnapshotTooLarge)?;
        conn.execute(
            "INSERT INTO messages(channel_id, message_id, payload) VALUES(?1, ?2, ?3)
             ON CONFLICT(channel_id, message_id) DO UPDATE SET payload = excluded.payload",
            params![channel, id, payload],
        )?;
        conn.execute(
            "INSERT INTO channels(id, updated_at) VALUES(?1, ?2)
             ON CONFLICT(id) DO UPDATE SET updated_at = excluded.updated_at",
            params![channel, now()],
        )?;
        conn.execute(
            "DELETE FROM messages WHERE channel_id = ?1 AND message_id NOT IN (
                 SELECT message_id FROM messages WHERE channel_id = ?1
                 ORDER BY message_id DESC LIMIT ?2
             )",
            params![channel, MAX_MESSAGES_PER_CHANNEL as i64],
        )?;
        prune_channels(&conn)?;
        Ok(())
    }

    pub fn delete_message(&self, channel: u64, id: u64) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::SnapshotTooLarge)?;
        conn.execute(
            "DELETE FROM messages WHERE channel_id = ?1 AND message_id = ?2",
            params![channel, id],
        )?;
        Ok(())
    }

    /// Newest `limit` messages for a channel, ascending by ID.
    pub fn messages(&self, channel: u64, limit: usize) -> Vec<(u64, String)> {
        let Ok(conn) = self.conn.lock() else {
            return Vec::new();
        };
        let limit = limit.clamp(1, MAX_MESSAGES_PER_CHANNEL) as i64;
        let Ok(mut statement) = conn.prepare(
            "SELECT message_id, payload FROM (
                 SELECT message_id, payload FROM messages WHERE channel_id = ?1
                 ORDER BY message_id DESC LIMIT ?2
             ) ORDER BY message_id ASC",
        ) else {
            return Vec::new();
        };
        statement
            .query_map(params![channel, limit], |row| {
                Ok((row.get::<_, u64>(0)?, row.get::<_, String>(1)?))
            })
            .map(|rows| rows.filter_map(Result::ok).collect())
            .unwrap_or_default()
    }

    pub fn clear(&self) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::SnapshotTooLarge)?;
        conn.execute_batch(
            "DELETE FROM messages; DELETE FROM channels; DELETE FROM snapshots; DELETE FROM meta;",
        )?;
        Ok(())
    }
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn prune_channels(conn: &Connection) -> Result<(), Error> {
    conn.execute(
        "DELETE FROM messages WHERE channel_id NOT IN (
             SELECT id FROM channels ORDER BY updated_at DESC LIMIT ?1
         )",
        params![MAX_CHANNELS as i64],
    )?;
    conn.execute(
        "DELETE FROM channels WHERE id NOT IN (
             SELECT id FROM channels ORDER BY updated_at DESC LIMIT ?1
         )",
        params![MAX_CHANNELS as i64],
    )?;
    Ok(())
}

fn migrate(conn: &mut Connection) -> Result<(), Error> {
    let version: i64 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    if version != SCHEMA_VERSION {
        // The cache is disposable. Recreate an unknown or older schema instead of
        // risking a partial migration over user data.
        let mut statement = conn.prepare(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
        )?;
        let names: Vec<String> = statement
            .query_map([], |row| row.get(0))?
            .filter_map(Result::ok)
            .collect();
        drop(statement);
        for name in names {
            let quoted = name.replace('"', "\"\"");
            conn.execute(&format!("DROP TABLE IF EXISTS \"{quoted}\""), [])?;
        }
    }
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS meta (
             key TEXT PRIMARY KEY,
             value TEXT NOT NULL
         );
         CREATE TABLE IF NOT EXISTS snapshots (
             key TEXT PRIMARY KEY,
             value TEXT NOT NULL,
             updated_at INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS channels (
             id INTEGER PRIMARY KEY,
             updated_at INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS messages (
             channel_id INTEGER NOT NULL,
             message_id INTEGER NOT NULL,
             payload TEXT NOT NULL,
             PRIMARY KEY(channel_id, message_id)
         );
         CREATE INDEX IF NOT EXISTS messages_channel
             ON messages(channel_id, message_id);",
    )?;
    conn.pragma_update(None, "user_version", SCHEMA_VERSION)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    static NEXT: AtomicU64 = AtomicU64::new(1);

    fn temp_dir() -> PathBuf {
        let path = std::env::temp_dir().join(format!(
            "panecord-cache-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&path);
        path
    }

    #[test]
    fn snapshots_roundtrip_and_oversized_values_are_rejected() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        assert_eq!(cache.schema_version(), SCHEMA_VERSION);
        cache
            .put_snapshot("account", r#"{"user":{"id":"1"}}"#)
            .unwrap();
        cache
            .put_snapshot("navigation", r#"{"guilds":[]}"#)
            .unwrap();
        assert_eq!(
            cache.get_snapshot("account").as_deref(),
            Some(r#"{"user":{"id":"1"}}"#)
        );
        assert_eq!(cache.get_snapshot("missing"), None);
        let too_large = "x".repeat(MAX_SNAPSHOT_BYTES + 1);
        assert!(matches!(
            cache.put_snapshot("account", &too_large),
            Err(Error::SnapshotTooLarge)
        ));
        cache.set_account_hash("hash").unwrap();
        assert_eq!(cache.account_hash().as_deref(), Some("hash"));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn messages_are_bounded_per_channel_and_by_channel_count() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        for id in 0..(MAX_MESSAGES_PER_CHANNEL + 100) {
            cache
                .upsert_message(1, id as u64, &format!(r#"{{"id":"{id}"}}"#))
                .unwrap();
        }
        let rows = cache.messages(1, MAX_MESSAGES_PER_CHANNEL + 100);
        assert_eq!(rows.len(), MAX_MESSAGES_PER_CHANNEL);
        assert_eq!(rows.first().unwrap().0, 100);
        assert_eq!(
            rows.last().unwrap().0,
            (MAX_MESSAGES_PER_CHANNEL + 99) as u64
        );
        cache.delete_message(1, 100).unwrap();
        assert_eq!(cache.messages(1, 1).len(), 1);
        for channel in 2..(MAX_CHANNELS as u64 + 5) {
            cache.upsert_message(channel, 1, r#"{"id":"1"}"#).unwrap();
        }
        let conn = cache.conn.lock().unwrap();
        let channels: i64 = conn
            .query_row("SELECT COUNT(*) FROM channels", [], |row| row.get(0))
            .unwrap();
        let messages: i64 = conn
            .query_row("SELECT COUNT(*) FROM messages", [], |row| row.get(0))
            .unwrap();
        assert!(channels <= MAX_CHANNELS as i64);
        assert!(messages <= (MAX_CHANNELS * MAX_MESSAGES_PER_CHANNEL) as i64);
        drop(conn);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn clear_removes_data_but_keeps_the_schema() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        cache.put_snapshot("account", "{}").unwrap();
        cache.upsert_message(1, 1, "{}").unwrap();
        cache.set_account_hash("hash").unwrap();
        cache.clear().unwrap();
        assert_eq!(cache.get_snapshot("account"), None);
        assert_eq!(cache.messages(1, 10).len(), 0);
        assert_eq!(cache.account_hash(), None);
        assert_eq!(cache.schema_version(), SCHEMA_VERSION);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn unknown_schema_is_recreated() {
        let dir = temp_dir();
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("panecord-cache-v1.sqlite3");
        {
            let conn = Connection::open(&path).unwrap();
            conn.execute_batch("CREATE TABLE legacy(x); PRAGMA user_version = 99;")
                .unwrap();
        }
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        assert_eq!(cache.schema_version(), SCHEMA_VERSION);
        assert_eq!(cache.get_snapshot("account"), None);
        let conn = cache.conn.lock().unwrap();
        let legacy: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='legacy'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(legacy, 0);
        drop(conn);
        let _ = std::fs::remove_dir_all(dir);
    }
}
