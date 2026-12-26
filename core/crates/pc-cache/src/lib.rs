//! Bounded SQLite cache for the account projection, navigation and recent messages.
//!
//! The cache is deliberately small and best-effort: callers may ignore write errors.
//! It never stores credentials. Snapshots are opaque JSON strings produced by the
//! bridge; messages are individual `pc_model::Message` payloads.
use pc_model::locks::LockRecover;
use rusqlite::{Connection, OpenFlags, OptionalExtension, params};
use std::{
    path::{Path, PathBuf},
    sync::{
        Mutex,
        atomic::{AtomicI64, Ordering},
    },
    time::{SystemTime, UNIX_EPOCH},
};

pub const SCHEMA_VERSION: i64 = 1;
/// Snapshot keys that describe this device, not an account. Owner changes and account
/// clears preserve them; everything else in `snapshots` belongs to the current owner.
pub const DEVICE_SNAPSHOT_KEYS: [&str; 2] = ["device_installation_id", "last_gateway_connect_ms"];
const ACCOUNT_HASH_KEY: &str = "account_hash";
const ACCOUNT_USER_ID_KEY: &str = "account_user_id";
/// Large accounts send READY payloads well above 8 MiB; a smaller bound silently disabled
/// the cache-first start for exactly the accounts that need it most. Writes run on the
/// cache writer thread, so the size does not stall the gateway.
pub const MAX_SNAPSHOT_BYTES: usize = 32 * 1024 * 1024;
pub const MAX_MESSAGE_BYTES: usize = 64 * 1024;
pub const MAX_MESSAGES_PER_CHANNEL: usize = 1_500;
pub const MAX_CHANNELS: usize = 64;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("cache owner changed")]
    OwnerChanged,
    #[error("sqlite: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("snapshot exceeds the cache limit")]
    SnapshotTooLarge,
    #[error("message exceeds the cache limit")]
    MessageTooLarge,
}

/// The file every account shared before each got its own. It now holds only the
/// device snapshots.
const SHARED_FILE: &str = "panecord-cache-v1.sqlite3";
const ACCOUNT_FILE_PREFIX: &str = "panecord-account-";

/// One account's database file, named by the SHA-256 of its account key.
fn account_file(key: &str) -> String {
    use sha2::{Digest, Sha256};
    format!(
        "{ACCOUNT_FILE_PREFIX}{:x}.sqlite3",
        Sha256::digest(key.as_bytes())
    )
}

/// Deletes one account's database and its sidecars. A missing file is success.
pub fn remove_account(dir: &str, user_id: u64) -> Result<(), Error> {
    remove_database(&Path::new(dir).join(account_file(&user_id.to_string())))
}

fn remove_database(path: &Path) -> Result<(), Error> {
    for suffix in ["", "-wal", "-shm"] {
        let mut file = path.as_os_str().to_owned();
        file.push(suffix);
        match std::fs::remove_file(&file) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error.into()),
            _ => {}
        }
    }
    Ok(())
}

pub struct CacheStore {
    /// The account this file belongs to; `None` for the shared file and for a token
    /// that names no user id.
    user_id: Option<u64>,
    session_owner: std::sync::OnceLock<(String, String)>,
    conn: Mutex<Connection>,
    /// Read-only WAL reader, so history and snapshot reads never wait behind a large write
    /// on `conn`. `None` when it could not be opened; reads then use `conn`.
    reader: Option<Mutex<Connection>>,
    path: PathBuf,
}

impl CacheStore {
    /// Opens or creates the cache in `dir`. The directory is created when missing.
    ///
    /// The cache holds account snapshots and message payloads, so the directory
    /// is owner-only (`0700`) and the database with its `-wal`/`-shm` sidecars
    /// is owner-only too (`0600`). Existing installs are tightened on open.
    pub fn open(dir: &str) -> Result<Self, Error> {
        Self::open_file(dir, SHARED_FILE, None)
    }

    /// Opens the database of one account. `key` is what names the file: the user id,
    /// or a token hash when the id is unknown.
    pub fn open_account(dir: &str, key: &str, user_id: Option<u64>) -> Result<Self, Error> {
        Self::open_file(dir, &account_file(key), user_id)
    }

    /// Opens the shared file for device snapshots. History an earlier version kept
    /// there moves to its owner's own file; what has no recorded owner is dropped.
    pub fn open_device(dir: &str) -> Result<Self, Error> {
        let store = Self::open(dir)?;
        if let Err(error) = store.move_shared_history(dir) {
            // Retried on the next launch; the content stays where it was.
            eprintln!("cache migration failed: {error}");
        }
        Ok(store)
    }

    fn move_shared_history(&self, dir: &str) -> Result<(), Error> {
        let mut conn = self.conn.lock_recover();
        if !conn.query_row("SELECT EXISTS(SELECT 1 FROM meta)", [], |row| row.get(0))? {
            return Ok(());
        }
        let owner: Option<u64> = conn
            .query_row(
                "SELECT value FROM meta WHERE key = ?1",
                params![ACCOUNT_USER_ID_KEY],
                |row| row.get::<_, String>(0),
            )
            .optional()?
            .and_then(|id| id.parse().ok());
        if let Some(owner) = owner {
            let target = Path::new(dir).join(account_file(&owner.to_string()));
            if !target.exists() {
                // Copied aside and renamed, so a half-written copy is never opened.
                let partial = target.with_extension("partial");
                remove_database(&partial)?;
                conn.execute("VACUUM INTO ?1", params![partial.to_string_lossy()])?;
                tighten_permissions(&partial, 0o600);
                std::fs::rename(&partial, &target)?;
            }
        }
        let tx = conn.transaction()?;
        clear_account_content(&tx)?;
        tx.commit()?;
        conn.execute_batch("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")?;
        Ok(())
    }

    fn open_file(dir: &str, file: &str, user_id: Option<u64>) -> Result<Self, Error> {
        create_private_dir(dir)?;
        let path = Path::new(dir).join(file);
        tighten_database_files(&path);
        let mut conn = Connection::open(&path)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        // Keep SQLite's page cache compact (2 MiB) since snapshots are read once at startup.
        conn.pragma_update(None, "cache_size", -2000)?;
        migrate(&mut conn)?;
        tighten_database_files(&path);
        let reader = Connection::open_with_flags(
            &path,
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )
        .and_then(|reader| {
            reader.pragma_update(None, "cache_size", -2000)?;
            Ok(reader)
        })
        .ok()
        .map(Mutex::new);
        Ok(Self {
            user_id,
            session_owner: Default::default(),
            conn: Mutex::new(conn),
            reader,
            path,
        })
    }

    /// Bind one client handle for life. An overlapping session may change the
    /// database owner, but this handle cannot follow it to the new account.
    ///
    /// Returns whether this token wrote the cache last, so its snapshots may be shown
    /// before the server answers. A new token of the same account keeps the history.
    pub fn bind_session(&self, hash: &str) -> Result<bool, Error> {
        let mut conn = self.conn.lock_recover();
        if self.session_owner.get().is_some() {
            return Err(Error::OwnerChanged);
        }
        let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let same_owner = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM meta WHERE key = ?1 AND value = ?2)",
            params![ACCOUNT_HASH_KEY, hash],
            |row| row.get::<_, bool>(0),
        )?;
        let recorded: Option<String> = tx
            .query_row(
                "SELECT value FROM meta WHERE key = ?1",
                params![ACCOUNT_USER_ID_KEY],
                |row| row.get(0),
            )
            .optional()?;
        let expected = self.user_id.map(|id| id.to_string());
        let foreign = expected.is_some() && recorded.is_some() && recorded != expected;
        let same_account = expected.is_some() && recorded == expected;
        if foreign || (!same_owner && !same_account) {
            clear_account_content(&tx)?;
        }
        set_owner(&tx, hash, expected.as_deref())?;
        // A token hash alone cannot distinguish two launches of the same account.
        let lease = tx.query_row(
            "INSERT OR REPLACE INTO meta(key,value) VALUES('session_lease', hex(randomblob(16))) RETURNING value",
            [], |row| row.get::<_, String>(0),
        )?;
        tx.commit()?;
        self.session_owner
            .set((hash.to_owned(), lease))
            .map_err(|_| Error::OwnerChanged)?;
        Ok(same_owner && !foreign)
    }

    fn verify_session(&self, tx: &Connection) -> Result<(), Error> {
        if let Some((owner, lease)) = self.session_owner.get() {
            verify_owner(tx, owner)?;
            if !tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM meta WHERE key='session_lease' AND value=?1)",
                [lease],
                |row| row.get::<_, bool>(0),
            )? {
                return Err(Error::OwnerChanged);
            }
        }
        Ok(())
    }

    /// Runs a read on the dedicated reader, falling back to the writer connection.
    fn read<R>(&self, f: impl FnOnce(&Connection) -> Option<R>) -> Option<R> {
        let lock = self.reader.as_ref().unwrap_or(&self.conn);
        let conn = lock.lock_recover();
        let tx = conn.unchecked_transaction().ok()?;
        self.verify_session(&tx).ok()?;
        let result = f(&tx);
        tx.commit().ok()?;
        result
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn schema_version(&self) -> i64 {
        let conn = self.conn.lock_recover();
        conn.query_row("PRAGMA user_version", [], |row| row.get(0))
            .ok()
            .unwrap_or(0)
    }

    /// Read both halves and the optional legacy owner id in the same SQLite
    /// snapshot as the session check. Reject oversized rows before copying them.
    pub fn ready_pair(&self) -> Option<(String, String, Option<String>)> {
        self.read(|conn| {
            conn.query_row(
                "SELECT a.value, n.value, (SELECT value FROM meta WHERE key = ?1)
                 FROM snapshots a CROSS JOIN snapshots n
                 WHERE a.key = 'account' AND n.key = 'navigation'
                 AND length(CAST(a.value AS BLOB)) <= ?2
                 AND length(CAST(n.value AS BLOB)) <= ?2",
                params![ACCOUNT_USER_ID_KEY, MAX_SNAPSHOT_BYTES as i64],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .ok()
        })
    }

    pub fn get_snapshot(&self, key: &str) -> Option<String> {
        self.read(|conn| {
            conn.query_row(
                "SELECT value FROM snapshots WHERE key = ?1",
                params![key],
                |row| row.get(0),
            )
            .optional()
            .ok()
            .flatten()
        })
    }

    pub fn put_snapshot(&self, key: &str, value: &str) -> Result<(), Error> {
        if value.len() > MAX_SNAPSHOT_BYTES {
            return Err(Error::SnapshotTooLarge);
        }
        let mut conn = self.conn.lock_recover();
        let tx = conn.transaction()?;
        self.verify_session(&tx)?;
        tx.execute(
            "INSERT INTO snapshots(key, value, updated_at) VALUES(?1, ?2, ?3)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at",
            params![key, value, now()],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn account_hash(&self) -> Option<String> {
        self.meta_value(ACCOUNT_HASH_KEY)
    }

    /// The user id recorded with the current owner, when a READY was written.
    pub fn account_user_id(&self) -> Option<String> {
        self.meta_value(ACCOUNT_USER_ID_KEY)
    }

    fn meta_value(&self, key: &str) -> Option<String> {
        self.read(|conn| {
            conn.query_row(
                "SELECT value FROM meta WHERE key = ?1",
                params![key],
                |row| row.get(0),
            )
            .optional()
            .ok()
            .flatten()
        })
    }

    pub fn set_account_hash(&self, hash: &str) -> Result<(), Error> {
        let conn = self.conn.lock_recover();
        if self.session_owner.get().is_some() {
            return Err(Error::OwnerChanged);
        }
        conn.execute(
            "INSERT INTO meta(key, value) VALUES('account_hash', ?1)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![hash],
        )?;
        Ok(())
    }

    /// Atomically drops everything the previous owner left and records the new owner.
    /// One transaction: a failure midway keeps the old owner and content untouched, so a
    /// later retry (or a disabled cache for this session) never exposes a half-swapped
    /// database. Device snapshots survive.
    pub fn replace_owner(&self, hash: &str, user_id: Option<&str>) -> Result<(), Error> {
        let mut conn = self.conn.lock_recover();
        if self.session_owner.get().is_some() {
            return Err(Error::OwnerChanged);
        }
        let tx = conn.transaction()?;
        clear_account_content(&tx)?;
        set_owner(&tx, hash, user_id)?;
        tx.commit()?;
        Ok(())
    }

    /// Refresh both READY snapshots for the claimed owner without losing history.
    pub fn write_ready(
        &self,
        hash: &str,
        user_id: Option<&str>,
        account: &str,
        navigation: &str,
    ) -> Result<(), Error> {
        if account.len() > MAX_SNAPSHOT_BYTES || navigation.len() > MAX_SNAPSHOT_BYTES {
            return Err(Error::SnapshotTooLarge);
        }
        if let (Some(expected), Some(actual)) = (self.user_id, user_id)
            && actual != expected.to_string()
        {
            return Err(Error::OwnerChanged);
        }
        let mut conn = self.conn.lock_recover();
        let tx = conn.transaction()?;
        verify_owner(&tx, hash)?;
        self.verify_session(&tx)?;
        let stamp = now();
        tx.execute(
            "INSERT INTO snapshots(key, value, updated_at) VALUES('account', ?1, ?2), ('navigation', ?3, ?2)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at",
            params![account, stamp, navigation],
        )?;
        set_owner(&tx, hash, user_id)?;
        tx.commit()?;
        Ok(())
    }

    /// Best-effort upsert of one message. Oversized payloads are skipped.
    pub fn upsert_message(&self, channel: u64, id: u64, payload: &str) -> Result<(), Error> {
        self.write_messages(channel, &[(id, payload)], &[])
    }

    /// Best-effort upsert of a page of messages in one transaction.
    pub fn upsert_messages<S: AsRef<str>>(
        &self,
        channel: u64,
        page: &[(u64, S)],
    ) -> Result<(), Error> {
        let page: Vec<(u64, &str)> = page.iter().map(|(id, json)| (*id, json.as_ref())).collect();
        self.write_messages(channel, &page, &[])
    }

    pub fn delete_message(&self, channel: u64, id: u64) -> Result<(), Error> {
        self.write_messages(channel, &[], &[id])
    }

    /// Applies upserts, then removals, for one channel in a single transaction. The
    /// per-channel and channel-count bounds are enforced once per call, not per row.
    pub fn write_messages(
        &self,
        channel: u64,
        upserts: &[(u64, &str)],
        removes: &[u64],
    ) -> Result<(), Error> {
        let mut conn = self.conn.lock_recover();
        let tx = conn.transaction()?;
        self.verify_session(&tx)?;
        let mut wrote = false;
        {
            let mut upsert = tx.prepare_cached(
                "INSERT INTO messages(channel_id, message_id, payload) VALUES(?1, ?2, ?3)
                 ON CONFLICT(channel_id, message_id) DO UPDATE SET payload = excluded.payload",
            )?;
            let mut delete = tx
                .prepare_cached("DELETE FROM messages WHERE channel_id = ?1 AND message_id = ?2")?;
            for (id, payload) in upserts {
                if payload.len() > MAX_MESSAGE_BYTES {
                    delete.execute(params![channel, id])?;
                    continue;
                }
                upsert.execute(params![channel, id, payload])?;
                wrote = true;
            }
            for id in removes {
                delete.execute(params![channel, id])?;
            }
        }
        if wrote {
            tx.execute(
                "INSERT INTO channels(id, updated_at) VALUES(?1, ?2)
                 ON CONFLICT(id) DO UPDATE SET updated_at = excluded.updated_at",
                params![channel, now()],
            )?;
            // Keep the newest rows: everything below the N-th newest ID goes.
            tx.execute(
                "DELETE FROM messages WHERE channel_id = ?1 AND message_id < (
                     SELECT message_id FROM messages WHERE channel_id = ?1
                     ORDER BY message_id DESC LIMIT 1 OFFSET ?2
                 )",
                params![channel, (MAX_MESSAGES_PER_CHANNEL - 1) as i64],
            )?;
            prune_channels(&tx)?;
        }
        tx.commit()?;
        Ok(())
    }

    /// Newest `limit` messages for a channel, ascending by ID.
    pub fn messages(&self, channel: u64, limit: usize) -> Vec<(u64, String)> {
        if limit == 0 {
            return Vec::new();
        }
        let limit = limit.min(MAX_MESSAGES_PER_CHANNEL) as i64;
        self.read(|conn| {
            let mut statement = conn
                .prepare_cached(
                    "SELECT message_id, payload FROM (
                         SELECT message_id, payload FROM messages WHERE channel_id = ?1
                         ORDER BY message_id DESC LIMIT ?2
                     ) ORDER BY message_id ASC",
                )
                .ok()?;
            statement
                .query_map(params![channel, limit], |row| {
                    Ok((row.get::<_, u64>(0)?, row.get::<_, String>(1)?))
                })
                .map(|rows| rows.filter_map(Result::ok).collect())
                .ok()
        })
        .unwrap_or_default()
    }

    /// Drops cached history and snapshots, keeps which account they belong to, and gives
    /// the space back to the file system.
    pub fn clear_content(&self) -> Result<(), Error> {
        let mut conn = self.conn.lock_recover();
        let tx = conn.transaction()?;
        self.verify_session(&tx)?;
        tx.execute_batch("DELETE FROM messages; DELETE FROM channels; DELETE FROM snapshots;")?;
        tx.commit()?;
        conn.execute_batch("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")?;
        Ok(())
    }

    /// Signs this account out of the disk: clears it, then deletes the file. Refused,
    /// like `clear`, when a newer session holds the database.
    pub fn destroy(&self) -> Result<(), Error> {
        self.clear()?;
        remove_database(&self.path)
    }

    /// Deletes the database of every other account in this one's folder.
    pub fn remove_other_accounts(&self) -> Result<(), Error> {
        let Some(dir) = self.path.parent() else {
            return Ok(());
        };
        for entry in std::fs::read_dir(dir)? {
            let path = entry?.path();
            let is_database = path
                .file_name()
                .and_then(|name| name.to_str())
                .is_some_and(|name| {
                    name.starts_with(ACCOUNT_FILE_PREFIX) && name.ends_with(".sqlite3")
                });
            if is_database && path != self.path {
                remove_database(&path)?;
            }
        }
        Ok(())
    }

    pub fn clear(&self) -> Result<(), Error> {
        let mut conn = self.conn.lock_recover();
        let tx = conn.transaction()?;
        self.verify_session(&tx)?;
        clear_account_content(&tx)?;
        tx.commit()?;
        Ok(())
    }
}

fn verify_owner(tx: &Connection, hash: &str) -> Result<(), Error> {
    let matches: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM meta WHERE key = ?1 AND value = ?2)",
        params![ACCOUNT_HASH_KEY, hash],
        |row| row.get(0),
    )?;
    if matches {
        Ok(())
    } else {
        Err(Error::OwnerChanged)
    }
}

/// Deletes messages, channels, account snapshots and owner marks in the caller's
/// transaction. Device snapshots (installation id, last connect) are not account data
/// and survive an owner change or a sign-out clear.
fn clear_account_content(tx: &rusqlite::Transaction<'_>) -> Result<(), Error> {
    tx.execute_batch("DELETE FROM messages; DELETE FROM channels; DELETE FROM meta;")?;
    tx.execute(
        "DELETE FROM snapshots WHERE key NOT IN (?1, ?2)",
        params![DEVICE_SNAPSHOT_KEYS[0], DEVICE_SNAPSHOT_KEYS[1]],
    )?;
    Ok(())
}

fn set_owner(
    tx: &rusqlite::Transaction<'_>,
    hash: &str,
    user_id: Option<&str>,
) -> Result<(), Error> {
    tx.execute(
        "INSERT INTO meta(key, value) VALUES(?1, ?2)
         ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        params![ACCOUNT_HASH_KEY, hash],
    )?;
    if let Some(user_id) = user_id {
        tx.execute(
            "INSERT INTO meta(key, value) VALUES(?1, ?2)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![ACCOUNT_USER_ID_KEY, user_id],
        )?;
    }
    Ok(())
}

fn create_private_dir(dir: &str) -> Result<(), Error> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        std::fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir)?;
    }
    #[cfg(not(unix))]
    {
        std::fs::create_dir_all(dir)?;
    }
    tighten_permissions(Path::new(dir), 0o700);
    Ok(())
}

fn tighten_database_files(path: &Path) {
    tighten_permissions(path, 0o600);
    for suffix in ["-wal", "-shm"] {
        let mut sidecar = path.as_os_str().to_owned();
        sidecar.push(suffix);
        tighten_permissions(Path::new(&sidecar), 0o600);
    }
}

fn tighten_permissions(path: &Path, mode: u32) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode));
    }
    #[cfg(not(unix))]
    {
        let _ = (path, mode);
    }
}

fn now() -> i64 {
    static LAST_STAMP: AtomicI64 = AtomicI64::new(0);
    let wall = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| (d.as_micros().min(i64::MAX as u128)) as i64)
        .unwrap_or(0);
    let mut prev = LAST_STAMP.load(Ordering::Relaxed);
    loop {
        let next = wall.max(prev.saturating_add(1));
        match LAST_STAMP.compare_exchange_weak(prev, next, Ordering::Relaxed, Ordering::Relaxed) {
            Ok(_) => return next,
            Err(observed) => prev = observed,
        }
    }
}

fn prune_channels(conn: &Connection) -> Result<(), Error> {
    // Counting the small channels table avoids scanning every cached message per write.
    let channels: i64 = conn.query_row("SELECT COUNT(*) FROM channels", [], |row| row.get(0))?;
    if channels <= MAX_CHANNELS as i64 {
        return Ok(());
    }
    conn.execute(
        "DELETE FROM messages WHERE channel_id NOT IN (
             SELECT id FROM channels ORDER BY updated_at DESC, id DESC LIMIT ?1
         )",
        params![MAX_CHANNELS as i64],
    )?;
    conn.execute(
        "DELETE FROM channels WHERE id NOT IN (
             SELECT id FROM channels ORDER BY updated_at DESC, id DESC LIMIT ?1
         )",
        params![MAX_CHANNELS as i64],
    )?;
    Ok(())
}

fn migrate(conn: &mut Connection) -> Result<(), Error> {
    let version: i64 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    if version == SCHEMA_VERSION {
        // Warm launch: the schema is current, so opening writes nothing.
        return Ok(());
    }
    {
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
         -- The primary key already orders rows by (channel_id, message_id).
         DROP INDEX IF EXISTS messages_channel;",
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
    fn current_schema_opens_without_writing() {
        let dir = temp_dir();
        drop(CacheStore::open(dir.to_str().unwrap()).unwrap());
        let path = dir.join("panecord-cache-v1.sqlite3");
        let watcher = Connection::open(&path).unwrap();
        let seen: i64 = watcher
            .query_row("PRAGMA data_version", [], |r| r.get(0))
            .unwrap();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        // data_version changes for a connection only when another connection commits.
        let after: i64 = watcher
            .query_row("PRAGMA data_version", [], |r| r.get(0))
            .unwrap();
        assert_eq!(seen, after);
        assert_eq!(cache.schema_version(), SCHEMA_VERSION);
    }

    #[test]
    fn reads_do_not_wait_for_the_writer() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        assert!(cache.reader.is_some());
        cache.upsert_message(1, 10, "{}").unwrap();
        cache.put_snapshot("navigation", "{\"a\":1}").unwrap();
        let _writer = cache.conn.lock().unwrap();
        assert_eq!(cache.messages(1, 10), vec![(10, "{}".to_owned())]);
        assert_eq!(
            cache.get_snapshot("navigation").as_deref(),
            Some("{\"a\":1}")
        );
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
        // A large account's READY (above the old 8 MiB bound) is still cached.
        let large = "x".repeat(12 * 1024 * 1024);
        cache.put_snapshot("account", &large).unwrap();
        assert_eq!(
            cache.get_snapshot("account").map(|v| v.len()),
            Some(large.len())
        );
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
        let conn = cache.conn.lock_recover();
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
    fn oversized_edit_removes_only_the_previous_message() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        cache
            .write_messages(7, &[(1, "old"), (2, "keep")], &[])
            .unwrap();
        cache.upsert_message(8, 1, "other").unwrap();
        let edit = "x".repeat(MAX_MESSAGE_BYTES + 1);
        cache.upsert_message(7, 1, &edit).unwrap();
        assert_eq!(cache.messages(7, 10), vec![(2, "keep".to_owned())]);
        assert_eq!(cache.messages(8, 10), vec![(1, "other".to_owned())]);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_page_is_written_in_one_call_and_still_bounded() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        let page: Vec<(u64, String)> = (0..(MAX_MESSAGES_PER_CHANNEL as u64 + 10))
            .map(|id| (id, format!(r#"{{"id":"{id}"}}"#)))
            .collect();
        cache.upsert_messages(7, &page).unwrap();
        let rows = cache.messages(7, MAX_MESSAGES_PER_CHANNEL + 10);
        assert_eq!(rows.len(), MAX_MESSAGES_PER_CHANNEL);
        assert_eq!(rows.first().unwrap().0, 10);
        cache
            .write_messages(7, &[(5_000, r#"{"id":"5000"}"#)], &[10, 11])
            .unwrap();
        let rows = cache.messages(7, MAX_MESSAGES_PER_CHANNEL);
        assert_eq!(rows.last().unwrap().0, 5_000);
        assert!(rows.iter().all(|(id, _)| *id != 10 && *id != 11));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn clearing_content_keeps_the_owner_and_frees_the_space() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        cache.set_account_hash("owner").unwrap();
        cache
            .put_snapshot("account", &"x".repeat(4 * 1024 * 1024))
            .unwrap();
        let size = || {
            std::fs::read_dir(&dir)
                .unwrap()
                .map(|entry| entry.unwrap().metadata().unwrap().len())
                .sum::<u64>()
        };
        assert!(size() > 4 * 1024 * 1024);
        cache.clear_content().unwrap();
        assert_eq!(cache.get_snapshot("account"), None);
        assert_eq!(cache.account_hash().as_deref(), Some("owner"));
        assert!(size() < 1024 * 1024);
    }

    #[test]
    fn replace_owner_drops_the_previous_accounts_content_but_keeps_device_keys() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        cache.set_account_hash("old").unwrap();
        cache.put_snapshot("account", "{}").unwrap();
        cache.put_snapshot("navigation", "{}").unwrap();
        cache.upsert_message(1, 1, "{}").unwrap();
        cache
            .put_snapshot("device_installation_id", "device-1")
            .unwrap();
        cache.replace_owner("new", Some("42")).unwrap();
        assert_eq!(cache.account_hash().as_deref(), Some("new"));
        assert_eq!(cache.account_user_id().as_deref(), Some("42"));
        assert_eq!(cache.get_snapshot("account"), None);
        assert_eq!(cache.get_snapshot("navigation"), None);
        assert_eq!(cache.messages(1, 10).len(), 0);
        assert_eq!(
            cache.get_snapshot("device_installation_id").as_deref(),
            Some("device-1")
        );
        // Reopening serves the new owner only.
        drop(cache);
        let reopened = CacheStore::open(dir.to_str().unwrap()).unwrap();
        assert_eq!(reopened.account_hash().as_deref(), Some("new"));
        assert_eq!(reopened.get_snapshot("account"), None);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn old_logout_cannot_clear_a_returning_account_or_rotated_token() {
        let dir = temp_dir();
        let open = || CacheStore::open(dir.to_str().unwrap()).unwrap();
        let old = open();
        assert!(!old.bind_session("a").unwrap());
        old.upsert_message(1, 1, "first").unwrap();
        for token in ["b", "a", "rotated", "a"] {
            let next = open();
            assert!(!next.bind_session(token).unwrap());
            assert!(next.messages(1, 10).is_empty());
            next.upsert_message(1, 2, "current").unwrap();
            assert!(old.clear().is_err());
            assert!(old.replace_owner("a", None).is_err());
            assert!(old.set_account_hash("a").is_err());
            assert!(old.upsert_message(1, 3, "stale").is_err());
            assert!(old.messages(1, 10).is_empty());
            let reopened = open();
            assert!(reopened.bind_session(token).unwrap());
            assert!(next.clear().is_err());
            assert_eq!(reopened.account_hash().as_deref(), Some(token));
            assert_eq!(reopened.messages(1, 10), vec![(2, "current".into())]);
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn interrupted_owner_change_rolls_back_history_and_lease() {
        let dir = temp_dir();
        let old = CacheStore::open(dir.to_str().unwrap()).unwrap();
        old.bind_session("a").unwrap();
        old.upsert_message(1, 1, "original").unwrap();
        old.conn.lock_recover().execute_batch("CREATE TRIGGER broken BEFORE INSERT ON meta BEGIN SELECT RAISE(ABORT,'fixture'); END;").unwrap();
        let new = CacheStore::open(dir.to_str().unwrap()).unwrap();
        assert!(new.bind_session("b").is_err());
        assert_eq!(old.account_hash().as_deref(), Some("a"));
        assert_eq!(old.messages(1, 10), vec![(1, "original".into())]);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn write_ready_lands_both_snapshots_and_the_owner_together() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        cache.replace_owner("hash-a", None).unwrap();
        cache
            .write_ready("hash-a", Some("1"), "acc-a", "nav-a")
            .unwrap();
        // An oversized navigation half is rejected before the transaction, so the
        // previous pair and owner stay readable together instead of half-swapping.
        let too_large = "x".repeat(MAX_SNAPSHOT_BYTES + 1);
        assert!(matches!(
            cache.write_ready("hash-b", Some("2"), "acc-b", &too_large),
            Err(Error::SnapshotTooLarge)
        ));
        assert_eq!(cache.account_hash().as_deref(), Some("hash-a"));
        assert_eq!(cache.get_snapshot("account").as_deref(), Some("acc-a"));
        assert_eq!(cache.get_snapshot("navigation").as_deref(), Some("nav-a"));
        cache.upsert_message(1, 1, "{}").unwrap();
        cache
            .write_ready("hash-a", Some("1"), "new", "nav")
            .unwrap();
        assert_eq!(cache.messages(1, 1).len(), 1);
        let old = CacheStore::open(dir.to_str().unwrap()).unwrap();
        old.bind_session("hash-a").unwrap();
        cache.replace_owner("hash-b", None).unwrap();
        cache
            .write_ready("hash-b", Some("2"), "acc-b", "nav-b")
            .unwrap();
        assert!(matches!(
            old.write_ready("hash-a", Some("1"), "old", "old"),
            Err(Error::OwnerChanged)
        ));
        assert!(old.upsert_message(1, 1, "old").is_err());
        assert!(old.get_snapshot("account").is_none());
        assert!(old.ready_pair().is_none());
        assert_eq!(
            cache.ready_pair(),
            Some(("acc-b".into(), "nav-b".into(), Some("2".into())))
        );
        assert!(old.clear().is_err());
        assert!(old.clear_content().is_err());
        assert_eq!(cache.account_hash().as_deref(), Some("hash-b"));
        assert_eq!(cache.account_user_id().as_deref(), Some("2"));
        assert_eq!(cache.get_snapshot("account").as_deref(), Some("acc-b"));
        assert_eq!(cache.get_snapshot("navigation").as_deref(), Some("nav-b"));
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
        let conn = cache.conn.lock_recover();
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

    #[cfg(unix)]
    fn mode_of(path: &Path) -> u32 {
        use std::os::unix::fs::PermissionsExt;
        std::fs::metadata(path).unwrap().permissions().mode() & 0o777
    }

    #[test]
    #[cfg(unix)]
    fn open_creates_private_dir_and_files_and_tightens_existing_installs() {
        let dir = temp_dir();
        std::fs::create_dir_all(&dir).unwrap();
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        // An existing install with world-readable files must be tightened on open.
        let existing = dir.join("panecord-cache-v1.sqlite3");
        {
            let conn = Connection::open(&existing).unwrap();
            conn.execute_batch("CREATE TABLE legacy(x);").unwrap();
        }
        std::fs::set_permissions(&existing, std::fs::Permissions::from_mode(0o644)).unwrap();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        cache.put_snapshot("account", "{}").unwrap();
        assert_eq!(mode_of(&dir), 0o700);
        assert_eq!(mode_of(&existing), 0o600);
        for suffix in ["-wal", "-shm"] {
            let mut sidecar = existing.as_os_str().to_owned();
            sidecar.push(suffix);
            let sidecar = Path::new(&sidecar);
            if sidecar.exists() {
                assert_eq!(mode_of(sidecar), 0o600, "{suffix}");
            }
        }
        drop(cache);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn second_bind_session_fails_without_changing_database_lease() {
        let dir = temp_dir();
        let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();
        cache.bind_session("hash-a").unwrap();
        let lease_before: String = cache
            .conn
            .lock_recover()
            .query_row(
                "SELECT value FROM meta WHERE key = 'session_lease'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert!(matches!(
            cache.bind_session("hash-b"),
            Err(Error::OwnerChanged)
        ));
        let lease_after: String = cache
            .conn
            .lock_recover()
            .query_row(
                "SELECT value FROM meta WHERE key = 'session_lease'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(lease_before, lease_after);
        drop(cache);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_new_token_keeps_its_accounts_history_and_a_foreign_owner_is_wiped() {
        let dir = temp_dir();
        let dir = dir.to_str().unwrap();
        let open = |id: u64| CacheStore::open_account(dir, "shared-key", Some(id)).unwrap();
        let first = open(1);
        assert!(!first.bind_session("token-a").unwrap());
        first.upsert_message(10, 1, "one").unwrap();
        let rotated = open(1);
        assert!(!rotated.bind_session("token-b").unwrap());
        assert_eq!(rotated.messages(10, 10), vec![(1, "one".into())]);
        assert!(
            rotated
                .write_ready("token-b", Some("2"), "{}", "{}")
                .is_err()
        );
        let foreign = open(2);
        assert!(!foreign.bind_session("token-b").unwrap());
        assert!(foreign.messages(10, 10).is_empty());
    }

    #[test]
    fn shared_history_moves_to_its_owners_file_and_device_keys_stay() {
        let dir = temp_dir();
        let dir = dir.to_str().unwrap();
        {
            let old = CacheStore::open(dir).unwrap();
            old.replace_owner("token-a", Some("42")).unwrap();
            old.upsert_message(10, 1, "old history").unwrap();
            old.put_snapshot("device_installation_id", "device")
                .unwrap();
        }
        let device = CacheStore::open_device(dir).unwrap();
        assert!(device.messages(10, 10).is_empty());
        assert!(device.account_hash().is_none());
        assert_eq!(
            device.get_snapshot("device_installation_id").unwrap(),
            "device"
        );
        let account = CacheStore::open_account(dir, "42", Some(42)).unwrap();
        assert!(account.bind_session("token-a").unwrap());
        assert_eq!(account.messages(10, 10), vec![(1, "old history".into())]);
    }

    #[test]
    fn removing_one_account_leaves_the_others() {
        let dir = temp_dir();
        let dir = dir.to_str().unwrap();
        let open = |id: u64| CacheStore::open_account(dir, &id.to_string(), Some(id)).unwrap();
        let (a, b, c) = (open(1), open(2), open(3));
        remove_account(dir, 2).unwrap();
        assert!(a.path().exists() && !b.path().exists() && c.path().exists());
        a.remove_other_accounts().unwrap();
        assert!(a.path().exists() && !c.path().exists());
        a.destroy().unwrap();
        assert!(!a.path().exists());
    }
}
