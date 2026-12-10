//! Profile features beyond the card itself: game boards, per-server profile editing and the
//! private nickname a friend can be given. Every route here is unofficial for normal accounts.

use crate::{Error, HttpClient, validate_id};
use serde::Serialize;
use serde_json::Value;

/// Widgets a profile response may carry that this client reads.
const MAX_WIDGETS: usize = 8;
const MAX_BOARD_TAGS: usize = 3;
const MAX_BOARD_COMMENT: usize = 256;
/// A board is looked up in at most this many games per request.
const MAX_GAME_LOOKUP: usize = 24;
const MAX_GAME_RESPONSE_ENTRIES: usize = 64;
const MAX_NICK: usize = 32;
const MAX_BIO: usize = 190;
const MAX_PRONOUNS: usize = 40;
/// A data URI longer than this is refused before it reaches the network (about 8 MB of image).
const MAX_IMAGE_DATA_URI: usize = 11 * 1024 * 1024;
const MAX_FRIEND_NICK: usize = 32;

/// The four boards Discord shows on a full profile.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BoardKind {
    Favorite,
    Rotation,
    Played,
    Wishlist,
}
impl BoardKind {
    fn from_wire(kind: &str) -> Option<Self> {
        Some(match kind {
            "favorite_games" => Self::Favorite,
            "current_games" => Self::Rotation,
            "played_games" => Self::Played,
            "want_to_play_games" => Self::Wishlist,
            _ => return None,
        })
    }
    /// The most games the board shows.
    pub fn limit(self) -> usize {
        match self {
            Self::Favorite => 1,
            Self::Rotation => 5,
            Self::Played | Self::Wishlist => 20,
        }
    }
}

/// One game entry on a board, before its name and artwork are looked up.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BoardGame {
    pub game_id: u64,
    pub comment: Option<String>,
    pub tags: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BoardWidget {
    pub kind: BoardKind,
    pub games: Vec<BoardGame>,
}

/// Reads the game widgets of a profile response. An unknown or malformed widget is skipped so
/// optional widget evolution never hides the rest of the profile, and each board keeps its
/// first occurrence only.
pub fn parse_board(widgets: &[Value]) -> Vec<BoardWidget> {
    let mut boards: Vec<BoardWidget> = Vec::new();
    for widget in widgets.iter().take(MAX_WIDGETS) {
        let Some(data) = widget.get("data") else {
            continue;
        };
        let Some(kind) = data
            .get("type")
            .and_then(Value::as_str)
            .and_then(BoardKind::from_wire)
        else {
            continue;
        };
        if boards.iter().any(|board| board.kind == kind) {
            continue;
        }
        let games = data
            .get("games")
            .and_then(Value::as_array)
            .map(|games| {
                games
                    .iter()
                    .filter_map(board_game)
                    .take(kind.limit())
                    .collect()
            })
            .unwrap_or_default();
        boards.push(BoardWidget { kind, games });
    }
    boards
}

fn board_game(value: &Value) -> Option<BoardGame> {
    let game_id = match value.get("game_id")? {
        Value::String(id) => id.parse::<u64>().ok()?,
        Value::Number(id) => id.as_u64()?,
        _ => return None,
    };
    if game_id == 0 {
        return None;
    }
    let comment = value
        .get("comment")
        .and_then(Value::as_str)
        .map(|text| {
            text.chars()
                .filter(|c| !c.is_control() || matches!(c, '\n' | '\t'))
                .take(MAX_BOARD_COMMENT)
                .collect::<String>()
        })
        .filter(|text| !text.trim().is_empty());
    let tags = value
        .get("tags")
        .and_then(Value::as_array)
        .map(|tags| {
            tags.iter()
                .filter_map(Value::as_str)
                .filter(|tag| {
                    !tag.is_empty()
                        && tag.len() <= 64
                        && tag.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
                })
                .take(MAX_BOARD_TAGS)
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default();
    Some(BoardGame {
        game_id,
        comment,
        tags,
    })
}

/// A game's name and artwork from `GET /games`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GameInfo {
    pub id: u64,
    pub name: String,
    pub icon_url: Option<String>,
    pub cover_url: Option<String>,
}

fn game_hash(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 128
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

/// Artwork is either a bare hash below the application's icon folder or a URL on Discord's
/// own media hosts; any other host is dropped rather than fetched.
fn game_artwork(id: u64, asset: Option<&Value>, legacy_hash: Option<&Value>) -> Option<String> {
    let from_hash = |hash: &str| {
        game_hash(hash)
            .then(|| format!("https://cdn.discordapp.com/app-icons/{id}/{hash}.png?size=256"))
    };
    if let Some(asset) = asset {
        let value = asset.get("value").and_then(Value::as_str);
        match (asset.get("type").and_then(Value::as_str), value) {
            (Some("hash"), Some(hash)) => {
                if let Some(url) = from_hash(hash) {
                    return Some(url);
                }
            }
            (Some("url"), Some(url)) if discord_media_url(url) => return Some(url.to_owned()),
            _ => {}
        }
    }
    legacy_hash.and_then(Value::as_str).and_then(from_hash)
}

fn discord_media_url(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://") else {
        return false;
    };
    let (host, _) = rest.split_once('/').unwrap_or((rest, ""));
    url.len() <= 2048
        && matches!(host, "cdn.discordapp.com" | "media.discordapp.net")
        && !url
            .bytes()
            .any(|b| b.is_ascii_control() || b == b'\\' || b == b'#')
}

fn game_info(value: &Value) -> Option<GameInfo> {
    let id = match value.get("id")? {
        Value::String(id) => id.parse::<u64>().ok()?,
        Value::Number(id) => id.as_u64()?,
        _ => return None,
    };
    let name = value.get("name")?.as_str()?.trim();
    if id == 0 || name.is_empty() || name.chars().count() > 128 {
        return None;
    }
    let media = value.get("media");
    Some(GameInfo {
        id,
        name: name.chars().filter(|c| !c.is_control()).collect(),
        icon_url: game_artwork(
            id,
            media.and_then(|m| m.get("icon")),
            value.get("icon_hash"),
        ),
        cover_url: game_artwork(
            id,
            media.and_then(|m| m.get("cover")),
            value.get("cover_image_hash"),
        ),
    })
}

/// What an edit of one server profile changes. An outer `None` leaves a field alone; an inner
/// `None` clears it.
#[derive(Debug, Default, Clone)]
pub struct ServerProfilePatch {
    pub nick: Option<Option<String>>,
    /// An already-encoded `data:image/...;base64,` URI.
    pub avatar: Option<Option<String>>,
    pub banner: Option<Option<String>>,
    pub bio: Option<String>,
    pub pronouns: Option<String>,
}

/// The account's own profile in one server, as the profile route reports it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ServerProfile {
    pub nick: Option<String>,
    pub bio: String,
    pub pronouns: String,
    pub avatar: Option<String>,
    pub banner: Option<String>,
}

#[derive(Serialize, Default)]
struct MemberPatch {
    #[serde(skip_serializing_if = "Option::is_none")]
    nick: Option<Option<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    avatar: Option<Option<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    banner: Option<Option<String>>,
}

#[derive(Serialize, Default)]
struct MetadataPatch {
    #[serde(skip_serializing_if = "Option::is_none")]
    bio: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pronouns: Option<String>,
}

fn valid_text(value: &str, max: usize, multiline: bool) -> bool {
    value.chars().count() <= max
        && value
            .chars()
            .all(|c| !c.is_control() || (multiline && matches!(c, '\n' | '\r' | '\t')))
}

/// An image upload is a base64 data URI of a type Discord accepts for avatars and banners.
fn valid_image_data_uri(uri: &str) -> bool {
    let Some(rest) = uri.strip_prefix("data:image/") else {
        return false;
    };
    let Some((kind, payload)) = rest.split_once(";base64,") else {
        return false;
    };
    uri.len() <= MAX_IMAGE_DATA_URI
        && matches!(kind, "png" | "jpeg" | "gif" | "webp")
        && !payload.is_empty()
        && payload
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/' | b'='))
}

impl ServerProfilePatch {
    fn is_empty(&self) -> bool {
        self.nick.is_none()
            && self.avatar.is_none()
            && self.banner.is_none()
            && self.bio.is_none()
            && self.pronouns.is_none()
    }

    fn valid(&self) -> bool {
        let image = |value: &Option<Option<String>>| {
            value
                .as_ref()
                .and_then(|inner| inner.as_deref())
                .is_none_or(valid_image_data_uri)
        };
        !self.is_empty()
            && self
                .nick
                .as_ref()
                .and_then(|inner| inner.as_deref())
                .is_none_or(|nick| !nick.trim().is_empty() && valid_text(nick, MAX_NICK, false))
            && image(&self.avatar)
            && image(&self.banner)
            && self
                .bio
                .as_deref()
                .is_none_or(|bio| valid_text(bio, MAX_BIO, true))
            && self
                .pronouns
                .as_deref()
                .is_none_or(|pronouns| valid_text(pronouns, MAX_PRONOUNS, false))
    }
}

impl HttpClient {
    /// Names and artwork for up to 24 games, so a profile board shows titles instead of ids.
    /// An id the service does not return is simply absent from the result.
    pub async fn games(&self, ids: &[u64]) -> Result<Vec<GameInfo>, Error> {
        let mut unique: Vec<u64> = Vec::new();
        for id in ids {
            validate_id(*id)?;
            if !unique.contains(id) {
                unique.push(*id);
            }
        }
        if unique.is_empty() {
            return Ok(Vec::new());
        }
        if unique.len() > MAX_GAME_LOOKUP {
            return Err(Error::InvalidResponse);
        }
        let query = unique
            .iter()
            .map(|id| format!("game_ids={id}"))
            .collect::<Vec<_>>()
            .join("&");
        let body: Value = self.request("GET", format!("/games?{query}"), None).await?;
        let entries = body.as_array().ok_or(Error::InvalidResponse)?;
        Ok(entries
            .iter()
            .take(MAX_GAME_RESPONSE_ENTRIES)
            .filter_map(game_info)
            .filter(|game| unique.contains(&game.id))
            .collect())
    }

    /// The account's own profile in one server, with no mutual data.
    pub async fn own_server_profile(&self, user: u64, guild: u64) -> Result<ServerProfile, Error> {
        validate_id(user)?;
        validate_id(guild)?;
        let response: Value = self
            .request_once(
                "GET",
                format!(
                    "/users/{user}/profile?with_mutual_guilds=false&with_mutual_friends=false&with_mutual_friends_count=false&guild_id={guild}"
                ),
                None,
            )
            .await?;
        server_profile(&response, user, guild)
    }

    /// Writes only the changed fields, once each, then reads the profile back so the caller
    /// sees what the service stored. The member route (nick, avatar, banner) and the profile
    /// route (bio, pronouns) are separate, so a patch may take one request or two.
    pub async fn modify_own_server_profile(
        &self,
        user: u64,
        guild: u64,
        patch: ServerProfilePatch,
    ) -> Result<ServerProfile, Error> {
        validate_id(user)?;
        validate_id(guild)?;
        if !patch.valid() {
            return Err(Error::InvalidProfile);
        }
        let member = MemberPatch {
            nick: patch.nick.clone(),
            avatar: patch.avatar.clone(),
            banner: patch.banner.clone(),
        };
        if member.nick.is_some() || member.avatar.is_some() || member.banner.is_some() {
            let body = serde_json::to_vec(&member).map_err(|_| Error::InvalidProfile)?;
            let _: serde::de::IgnoredAny = self
                .request_once("PATCH", format!("/guilds/{guild}/members/@me"), Some(body))
                .await?;
        }
        if patch.bio.is_some() || patch.pronouns.is_some() {
            let metadata = MetadataPatch {
                bio: patch.bio.clone(),
                pronouns: patch.pronouns.clone(),
            };
            let body = serde_json::to_vec(&metadata).map_err(|_| Error::InvalidProfile)?;
            let _: serde::de::IgnoredAny = self
                .request_once("PATCH", format!("/guilds/{guild}/profile/@me"), Some(body))
                .await?;
        }
        let saved = self.own_server_profile(user, guild).await?;
        let unconfirmed = patch
            .nick
            .as_ref()
            .is_some_and(|nick| nick.as_deref() != saved.nick.as_deref())
            || patch.bio.as_ref().is_some_and(|bio| *bio != saved.bio)
            || patch
                .pronouns
                .as_ref()
                .is_some_and(|pronouns| *pronouns != saved.pronouns)
            || patch
                .avatar
                .as_ref()
                .is_some_and(|avatar| avatar.is_some() != saved.avatar.is_some())
            || patch
                .banner
                .as_ref()
                .is_some_and(|banner| banner.is_some() != saved.banner.is_some());
        if unconfirmed {
            return Err(Error::InvalidResponse);
        }
        Ok(saved)
    }

    /// Gives a friend a private nickname, or clears it with `None`. Only the account sees it.
    pub async fn set_friend_nickname(
        &self,
        user: u64,
        nickname: Option<String>,
    ) -> Result<(), Error> {
        validate_id(user)?;
        if let Some(nickname) = &nickname
            && (nickname.trim().is_empty() || !valid_text(nickname, MAX_FRIEND_NICK, false))
        {
            return Err(Error::InvalidProfile);
        }
        let body = serde_json::json!({ "nickname": nickname });
        let _: serde::de::IgnoredAny = self
            .request_once(
                "PATCH",
                format!("/users/@me/relationships/{user}"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }
}

/// The longest external image URL a presence may name.
pub const MAX_EXTERNAL_URL: usize = 512;

/// An external presence image must be an ordinary absolute HTTPS URL, never a local or
/// credentialed one.
pub fn external_image_url(value: &str) -> bool {
    value.strip_prefix("https://").is_some_and(|rest| {
        let host = rest.split(['/', '?', '#']).next().unwrap_or_default();
        !host.is_empty()
            && !host.contains('@')
            && value.len() <= MAX_EXTERNAL_URL
            && !value.chars().any(|c| c.is_control() || c.is_whitespace())
    })
}

impl HttpClient {
    /// The registered name of one application, as the desktop client asks when a game
    /// connects over local RPC (`GET /oauth2/applications/{id}/rpc`). Rich Presence carries
    /// no name of its own, so the name shown to other members comes from here.
    pub async fn rpc_application_name(&self, application: u64) -> Result<String, Error> {
        validate_id(application)?;
        let body: Value = self
            .request(
                "GET",
                format!("/oauth2/applications/{application}/rpc"),
                None,
            )
            .await?;
        let name = body
            .get("name")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|name| !name.is_empty() && name.chars().count() <= 128)
            .ok_or(Error::InvalidResponse)?;
        Ok(name.to_string())
    }

    /// The uploaded Rich Presence assets of one application as `(name, id)` pairs, as the
    /// desktop client asks when a game names an asset instead of giving its id
    /// (`GET /oauth2/applications/{id}/assets`). Names are matched exactly as sent;
    /// Discord folds uploaded names to lowercase, and so does the game.
    pub async fn application_assets(
        &self,
        application: u64,
    ) -> Result<Vec<(String, String)>, Error> {
        validate_id(application)?;
        let body: Value = self
            .request(
                "GET",
                format!("/oauth2/applications/{application}/assets"),
                None,
            )
            .await?;
        let entries = body.as_array().ok_or(Error::InvalidResponse)?;
        if entries.len() > 512 {
            return Err(Error::InvalidResponse);
        }
        let mut assets = Vec::new();
        for entry in entries {
            let (Some(name), Some(id)) = (
                entry.get("name").and_then(Value::as_str),
                entry.get("id").and_then(Value::as_str),
            ) else {
                continue;
            };
            if name.is_empty()
                || name.chars().count() > 128
                || id.is_empty()
                || id.len() > 32
                || !id.bytes().all(|b| b.is_ascii_digit())
            {
                continue;
            }
            assets.push((name.to_string(), id.to_string()));
        }
        Ok(assets)
    }

    /// Turns image URLs into the `mp:` keys a presence may carry. Discord fetches the image;
    /// this client never does. The answer is in request order.
    pub async fn external_assets(
        &self,
        application: u64,
        urls: &[String],
    ) -> Result<Vec<String>, Error> {
        validate_id(application)?;
        if urls.is_empty() || urls.len() > 2 || !urls.iter().all(|url| external_image_url(url)) {
            return Err(Error::InvalidResponse);
        }
        let body: Value = self
            .request(
                "POST",
                format!("/applications/{application}/external-assets"),
                Some(serde_json::json!({ "urls": urls }).to_string().into_bytes()),
            )
            .await?;
        let entries = body.as_array().ok_or(Error::InvalidResponse)?;
        if entries.len() != urls.len() {
            return Err(Error::InvalidResponse);
        }
        entries
            .iter()
            .map(|entry| {
                let path = entry
                    .get("external_asset_path")
                    .and_then(Value::as_str)
                    .filter(|path| {
                        path.starts_with("external/")
                            && path.len() <= 256
                            && !path.bytes().any(|b| b.is_ascii_control() || b == b'\\')
                    })
                    .ok_or(Error::InvalidResponse)?;
                Ok(format!("mp:{path}"))
            })
            .collect()
    }
}

fn server_profile(response: &Value, user: u64, guild: u64) -> Result<ServerProfile, Error> {
    let id = response
        .get("user")
        .and_then(|user| user.get("id"))
        .and_then(Value::as_str)
        .and_then(|id| id.parse::<u64>().ok());
    if id != Some(user) {
        return Err(Error::InvalidResponse);
    }
    let member = response.get("guild_member");
    let profile = response.get("guild_member_profile");
    if profile
        .and_then(|p| p.get("guild_id"))
        .and_then(Value::as_str)
        .and_then(|id| id.parse::<u64>().ok())
        .is_some_and(|found| found != guild)
    {
        return Err(Error::InvalidResponse);
    }
    let text = |value: Option<&Value>, key: &str| {
        value
            .and_then(|v| v.get(key))
            .and_then(Value::as_str)
            .map(str::to_owned)
    };
    let hash = |value: Option<String>| value.filter(|hash| game_hash(hash));
    Ok(ServerProfile {
        nick: text(member, "nick").filter(|nick| valid_text(nick, MAX_NICK, false)),
        bio: text(profile, "bio")
            .or_else(|| text(member, "bio"))
            .filter(|bio| valid_text(bio, MAX_BIO, true))
            .unwrap_or_default(),
        pronouns: text(profile, "pronouns")
            .filter(|pronouns| valid_text(pronouns, MAX_PRONOUNS, false))
            .unwrap_or_default(),
        avatar: hash(text(member, "avatar")),
        banner: hash(text(profile, "banner").or_else(|| text(member, "banner"))),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    #[test]
    fn a_board_keeps_known_widgets_once_and_bounds_their_games() {
        let widgets = vec![
            json!({"data":{"type":"favorite_games","games":[
                {"game_id":"10","comment":"best  ","tags":["co_op","bad tag","a","b","c"]},
                {"game_id":"11"}
            ]}}),
            json!({"data":{"type":"favorite_games","games":[{"game_id":"99"}]}}),
            json!({"data":{"type":"mystery","games":[{"game_id":"1"}]}}),
            json!({"data":{"type":"want_to_play_games","games":[{"game_id":0},{"game_id":"x"},{"game_id":12}]}}),
            json!("garbage"),
        ];
        let boards = parse_board(&widgets);
        assert_eq!(boards.len(), 2);
        assert_eq!(boards[0].kind, BoardKind::Favorite);
        assert_eq!(boards[0].games.len(), 1, "favorite shows one game");
        assert_eq!(boards[0].games[0].game_id, 10);
        assert_eq!(boards[0].games[0].tags, vec!["co_op", "a", "b"]);
        assert_eq!(boards[1].kind, BoardKind::Wishlist);
        assert_eq!(boards[1].games.len(), 1);
        assert_eq!(boards[1].games[0].game_id, 12);
        assert!(parse_board(&[]).is_empty());
    }

    #[tokio::test]
    async fn games_resolve_names_and_only_discord_artwork() {
        let (client, transport) = client(vec![response(
            200,
            json!([
                {"id":"10","name":"Game","media":{"icon":{"type":"hash","value":"abc123"},"cover":{"type":"url","value":"https://cdn.discordapp.com/x/cover.png"}}},
                {"id":"11","name":"Other","media":{"cover":{"type":"url","value":"https://evil.example/c.png"}},"icon_hash":"legacy_1"},
                {"id":"77","name":"Unrequested"},
                {"id":"12","name":"  "}
            ]),
            &[],
        )]);
        let games = client.games(&[10, 11, 12, 10]).await.unwrap();
        assert_eq!(games.len(), 2);
        assert_eq!(
            games[0].icon_url.as_deref(),
            Some("https://cdn.discordapp.com/app-icons/10/abc123.png?size=256")
        );
        assert_eq!(
            games[0].cover_url.as_deref(),
            Some("https://cdn.discordapp.com/x/cover.png")
        );
        assert_eq!(games[1].cover_url, None, "a foreign host is never fetched");
        assert_eq!(
            games[1].icon_url.as_deref(),
            Some("https://cdn.discordapp.com/app-icons/11/legacy_1.png?size=256")
        );
        assert!(
            transport.requests.lock().unwrap()[0]
                .1
                .url
                .ends_with("/games?game_ids=10&game_ids=11&game_ids=12")
        );
        assert!(client.games(&[]).await.unwrap().is_empty());
        assert!(client.games(&[0]).await.is_err());
    }

    fn profile_json(nick: &str, bio: &str, avatar: Value) -> Value {
        json!({
            "user": {"id":"1","username":"me"},
            "guild_member": {"nick": nick, "avatar": avatar, "roles": []},
            "guild_member_profile": {"guild_id":"10","bio": bio, "pronouns":"they/them"}
        })
    }

    #[tokio::test]
    async fn a_server_profile_edit_uses_both_routes_and_confirms_the_readback() {
        let (client, transport) = client(vec![
            response(200, json!({"user":{"id":"1"},"roles":[]}), &[]),
            response(200, json!({"guild_id":"10"}), &[]),
            response(
                200,
                profile_json("Server Nick", "Server bio", json!(null)),
                &[],
            ),
        ]);
        let saved = client
            .modify_own_server_profile(
                1,
                10,
                ServerProfilePatch {
                    nick: Some(Some("Server Nick".into())),
                    avatar: Some(None),
                    bio: Some("Server bio".into()),
                    pronouns: Some("they/them".into()),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        assert_eq!(saved.nick.as_deref(), Some("Server Nick"));
        assert_eq!(saved.bio, "Server bio");
        assert_eq!(saved.pronouns, "they/them");
        assert_eq!(saved.avatar, None);
        let requests = transport.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert_eq!(requests[0].1.method, "PATCH");
        assert!(requests[0].1.url.ends_with("/guilds/10/members/@me"));
        assert_eq!(
            serde_json::from_slice::<Value>(requests[0].1.body.as_deref().unwrap()).unwrap(),
            json!({"nick":"Server Nick","avatar":null})
        );
        assert!(requests[1].1.url.ends_with("/guilds/10/profile/@me"));
        assert_eq!(
            serde_json::from_slice::<Value>(requests[1].1.body.as_deref().unwrap()).unwrap(),
            json!({"bio":"Server bio","pronouns":"they/them"})
        );
        assert_eq!(requests[2].1.method, "GET");
        assert!(requests[2].1.url.contains("guild_id=10"));
    }

    #[tokio::test]
    async fn a_server_profile_edit_rejects_bad_input_and_unconfirmed_writes() {
        let (client, transport) = client(vec![
            response(200, json!({}), &[]),
            response(200, profile_json("Old", "", json!(null)), &[]),
        ]);
        for invalid in [
            ServerProfilePatch::default(),
            ServerProfilePatch {
                nick: Some(Some("x".repeat(MAX_NICK + 1))),
                ..Default::default()
            },
            ServerProfilePatch {
                nick: Some(Some("  ".into())),
                ..Default::default()
            },
            ServerProfilePatch {
                avatar: Some(Some("https://example.com/a.png".into())),
                ..Default::default()
            },
            ServerProfilePatch {
                pronouns: Some("a\nb".into()),
                ..Default::default()
            },
        ] {
            assert!(matches!(
                client.modify_own_server_profile(1, 10, invalid).await,
                Err(Error::InvalidProfile)
            ));
        }
        assert!(transport.requests.lock().unwrap().is_empty());
        // The service answers but the readback still shows the old nickname.
        let result = client
            .modify_own_server_profile(
                1,
                10,
                ServerProfilePatch {
                    nick: Some(Some("New".into())),
                    ..Default::default()
                },
            )
            .await;
        assert!(matches!(result, Err(Error::InvalidResponse)));
        // A readback for another server or user is never trusted.
        assert!(server_profile(&json!({"user":{"id":"2"}}), 1, 10).is_err());
        assert!(
            server_profile(
                &json!({"user":{"id":"1"},"guild_member_profile":{"guild_id":"11"}}),
                1,
                10
            )
            .is_err()
        );
    }

    #[tokio::test]
    async fn external_assets_become_media_proxy_keys_in_order() {
        let (client, transport) = client(vec![
            response(
                200,
                json!([{"external_asset_path":"external/a/https/x.png"},{"external_asset_path":"external/b/https/y.png"}]),
                &[],
            ),
            response(200, json!([]), &[]),
        ]);
        let urls = vec![
            "https://example.com/x.png".to_owned(),
            "https://example.com/y.png".to_owned(),
        ];
        assert_eq!(
            client.external_assets(5, &urls).await.unwrap(),
            vec!["mp:external/a/https/x.png", "mp:external/b/https/y.png"]
        );
        assert!(
            client.external_assets(5, &urls).await.is_err(),
            "short answer"
        );
        assert!(client.external_assets(0, &urls).await.is_err());
        assert!(
            client
                .external_assets(5, &["http://example.com/x.png".to_owned()])
                .await
                .is_err()
        );
        let requests = transport.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert!(
            requests[0]
                .1
                .url
                .ends_with("/applications/5/external-assets")
        );
    }

    #[tokio::test]
    async fn rpc_application_name_and_assets_use_the_oauth2_routes() {
        let (client, transport) = client(vec![
            response(200, json!({"id":"5","name":"Fixture Game"}), &[]),
            response(
                200,
                json!([
                    {"id":"111","name":"cover","type":1},
                    {"id":"not-a-snowflake","name":"bad","type":1},
                    {"name":"no-id"},
                    {"id":"222","name":"logo","type":2}
                ]),
                &[],
            ),
            response(200, json!({"name":"  "}), &[]),
            response(200, json!({"name":42}), &[]),
        ]);
        assert_eq!(
            client.rpc_application_name(5).await.unwrap(),
            "Fixture Game"
        );
        assert!(client.rpc_application_name(0).await.is_err());
        assert_eq!(
            client.application_assets(5).await.unwrap(),
            vec![
                ("cover".to_string(), "111".to_string()),
                ("logo".to_string(), "222".to_string())
            ]
        );
        assert!(client.rpc_application_name(5).await.is_err());
        assert!(client.rpc_application_name(5).await.is_err());
        let requests = transport.requests.lock().unwrap();
        assert_eq!(requests.len(), 4);
        assert!(requests[0].1.url.ends_with("/oauth2/applications/5/rpc"));
        assert!(requests[1].1.url.ends_with("/oauth2/applications/5/assets"));
    }

    #[tokio::test]
    async fn a_friend_nickname_is_patched_or_cleared() {
        let (client, transport) = client(vec![
            response(204, json!({}), &[]),
            response(204, json!({}), &[]),
        ]);
        client
            .set_friend_nickname(7, Some("Buddy".into()))
            .await
            .unwrap();
        client.set_friend_nickname(7, None).await.unwrap();
        for bad in ["", "   ", &"x".repeat(MAX_FRIEND_NICK + 1)] {
            assert!(matches!(
                client.set_friend_nickname(7, Some(bad.to_owned())).await,
                Err(Error::InvalidProfile)
            ));
        }
        assert!(client.set_friend_nickname(0, None).await.is_err());
        let requests = transport.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].1.method, "PATCH");
        assert!(requests[0].1.url.ends_with("/users/@me/relationships/7"));
        assert_eq!(
            serde_json::from_slice::<Value>(requests[0].1.body.as_deref().unwrap()).unwrap(),
            json!({"nickname":"Buddy"})
        );
        assert_eq!(
            serde_json::from_slice::<Value>(requests[1].1.body.as_deref().unwrap()).unwrap(),
            json!({"nickname":null})
        );
    }
}
