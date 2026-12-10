//! The account's connected accounts. See docs/account-connections.md.
use crate::{Error, HttpClient};

/// Discord's documented connection types (Discord Userdoccers, Connected Accounts). A type
/// outside this set is rejected before the transport, because the delete route puts it in
/// the path. Services that can no longer be added (`instagram`, `skype`, `samsung`) stay
/// listed so an existing connection of that type can still be removed.
pub const CONNECTION_TYPES: [&str; 30] = [
    "amazon-music",
    "battlenet",
    "bluesky",
    "bungie",
    "contacts",
    "crunchyroll",
    "domain",
    "ebay",
    "epicgames",
    "facebook",
    "github",
    "instagram",
    "leagueoflegends",
    "mastodon",
    "paypal",
    "playstation",
    "playstation-stg",
    "reddit",
    "roblox",
    "riotgames",
    "samsung",
    "soundcloud",
    "spotify",
    "skype",
    "steam",
    "tiktok",
    "twitch",
    "twitter",
    "xbox",
    "youtube",
];

/// The providers the official desktop client offers through its browser authorization
/// flow. `domain` is excluded because it has no OAuth flow (Discord verifies ownership
/// through a DNS TXT record instead), and `ebay`/`crunchyroll`/`amazon-music`/`paypal`
/// are not offered as addable connections by the desktop client. `playstation-stg` is a
/// staging variant and is never offered.
pub const ADDABLE_CONNECTION_TYPES: [&str; 20] = [
    "battlenet",
    "bluesky",
    "bungie",
    "epicgames",
    "facebook",
    "github",
    "leagueoflegends",
    "mastodon",
    "playstation",
    "reddit",
    "riotgames",
    "roblox",
    "soundcloud",
    "spotify",
    "steam",
    "tiktok",
    "twitch",
    "twitter",
    "xbox",
    "youtube",
];

/// One connected account. `kind` is Discord's `type`; `id` is the account id on that
/// service, not a snowflake, so both are strings.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Connection {
    pub id: String,
    pub name: String,
    pub kind: String,
    pub revoked: Option<bool>,
    pub verified: Option<bool>,
    pub friend_sync: Option<bool>,
    pub show_activity: Option<bool>,
    pub two_way_link: Option<bool>,
    /// 0 is shown to everyone, 1 is hidden.
    pub visibility: Option<u64>,
}

/// A connection type is a fixed token, so anything else is refused rather than escaped.
fn validate_type(kind: &str) -> Result<(), Error> {
    if CONNECTION_TYPES.contains(&kind) {
        Ok(())
    } else {
        Err(Error::InvalidName)
    }
}

/// A connection id is opaque and appears in the path, so it is limited to the URL-safe set
/// Discord uses.
fn validate_connection_id(id: &str) -> Result<(), Error> {
    if id.is_empty()
        || id.len() > 128
        || !id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.' | ':' | '@'))
    {
        return Err(Error::InvalidId);
    }
    Ok(())
}

fn connection(value: &serde_json::Value) -> Option<Connection> {
    let id = value.get("id")?.as_str()?.to_string();
    let kind = value.get("type")?.as_str()?.to_string();
    let flag = |key: &str| value.get(key).and_then(serde_json::Value::as_bool);
    Some(Connection {
        id,
        name: value
            .get("name")
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default()
            .to_string(),
        kind,
        revoked: flag("revoked"),
        verified: flag("verified"),
        friend_sync: flag("friend_sync"),
        show_activity: flag("show_activity"),
        two_way_link: flag("two_way_link"),
        visibility: value.get("visibility").and_then(serde_json::Value::as_u64),
    })
}

impl HttpClient {
    /// The account's connected accounts. A malformed entry is skipped rather than failing
    /// the whole read, since one bad row should not hide the rest.
    pub async fn user_connections(&self) -> Result<Vec<Connection>, Error> {
        let body: serde_json::Value = self
            .request("GET", "/users/@me/connections".to_string(), None)
            .await?;
        let list = body.as_array().ok_or(Error::InvalidResponse)?;
        Ok(list.iter().filter_map(connection).collect())
    }

    /// The session-only Spotify bearer for one linked connection. Discord's route is
    /// unofficial (the same one discord.py-self reads a connection token from); the token
    /// grants Spotify's `user-read-playback-state` scope and is never persisted here.
    pub async fn spotify_access_token(&self, connection_id: &str) -> Result<String, Error> {
        validate_connection_id(connection_id)?;
        let body: serde_json::Value = self
            .request(
                "GET",
                format!("/users/@me/connections/spotify/{connection_id}/access-token"),
                None,
            )
            .await?;
        let token = body
            .get("access_token")
            .and_then(serde_json::Value::as_str)
            .filter(|token| {
                !token.is_empty()
                    && token.len() <= 8192
                    && token.bytes().all(|b| b.is_ascii_graphic())
            })
            .ok_or(Error::InvalidResponse)?;
        Ok(token.to_string())
    }

    /// The browser authorization address for one new connection of this type.
    ///
    /// `GET /connections/{type}/authorize` answers `{url}`: the provider's own OAuth page,
    /// whose redirect comes back to a `discord.com` callback page. That page finishes the
    /// flow with the browser's Discord session (`POST /connections/{type}/callback`), so a
    /// third-party client cannot receive the code itself. The caller opens the URL in the
    /// default browser and refreshes the connection list afterwards; Discord also fires a
    /// `USER_CONNECTIONS_UPDATE` gateway event when the connection is created.
    pub async fn connection_authorize_url(&self, kind: &str) -> Result<String, Error> {
        if !ADDABLE_CONNECTION_TYPES.contains(&kind) {
            return Err(Error::InvalidName);
        }
        let body: serde_json::Value = self
            .request("GET", format!("/connections/{kind}/authorize"), None)
            .await?;
        let url = body
            .get("url")
            .and_then(serde_json::Value::as_str)
            .filter(|url| {
                url.len() <= 2048
                    && url.starts_with("https://")
                    && !url.chars().any(|c| c.is_control() || c.is_whitespace())
            })
            .ok_or(Error::InvalidResponse)?;
        Ok(url.to_string())
    }

    /// Removes one connected account. Discord answers 204 with no body.
    pub async fn delete_user_connection(&self, kind: &str, id: &str) -> Result<(), Error> {
        validate_type(kind)?;
        validate_connection_id(id)?;
        let _: serde_json::Value = self
            .request_once(
                "DELETE",
                format!("/users/@me/connections/{kind}/{id}"),
                None,
            )
            .await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    #[tokio::test]
    async fn reads_every_connection_field() {
        let (c, f) = client(vec![response(
            200,
            json!([
                {
                    "id": "abc-1",
                    "name": "someone",
                    "type": "github",
                    "revoked": false,
                    "verified": true,
                    "friend_sync": true,
                    "show_activity": false,
                    "two_way_link": true,
                    "visibility": 1
                },
                {"id": "steam-9", "name": "player", "type": "steam"}
            ]),
            &[],
        )]);
        let connections = c.user_connections().await.unwrap();
        assert_eq!(connections.len(), 2);
        assert_eq!(
            connections[0],
            Connection {
                id: "abc-1".into(),
                name: "someone".into(),
                kind: "github".into(),
                revoked: Some(false),
                verified: Some(true),
                friend_sync: Some(true),
                show_activity: Some(false),
                two_way_link: Some(true),
                visibility: Some(1),
            }
        );
        // A row without the optional flags keeps them absent rather than defaulting to false.
        assert_eq!(connections[1].kind, "steam");
        assert_eq!(connections[1].verified, None);
        assert_eq!(connections[1].visibility, None);
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/users/@me/connections"
        );
        assert_eq!(requests[0].1.method, "GET");
    }

    #[tokio::test]
    async fn a_malformed_row_is_skipped_rather_than_failing_the_read() {
        let (c, _f) = client(vec![response(
            200,
            json!([
                {"name": "no id", "type": "github"},
                {"id": "x", "type": "github"},
                {"id": "y", "name": "no type"}
            ]),
            &[],
        )]);
        let connections = c.user_connections().await.unwrap();
        assert_eq!(connections.len(), 1);
        assert_eq!(connections[0].id, "x");
    }

    #[tokio::test]
    async fn a_non_array_body_is_an_invalid_response() {
        let (c, _f) = client(vec![response(200, json!({"connections": []}), &[])]);
        assert!(matches!(
            c.user_connections().await,
            Err(Error::InvalidResponse)
        ));
    }

    #[tokio::test]
    async fn reads_a_spotify_access_token_from_the_connection_route() {
        let (c, f) = client(vec![response(
            200,
            json!({"access_token": "synthetic-spotify-token"}),
            &[],
        )]);
        assert_eq!(
            c.spotify_access_token("synthetic_123").await.unwrap(),
            "synthetic-spotify-token"
        );
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/users/@me/connections/spotify/synthetic_123/access-token"
        );
        assert_eq!(requests[0].1.method, "GET");
    }

    #[tokio::test]
    async fn rejects_an_unsafe_spotify_connection_id_before_the_transport() {
        let (c, f) = client(vec![]);
        for id in ["", "a/b", "a?b", "a#b", "a b", "a%2fb"] {
            assert!(
                matches!(c.spotify_access_token(id).await, Err(Error::InvalidId)),
                "{id}"
            );
        }
        assert!(f.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_malformed_spotify_token_body_is_an_invalid_response() {
        for body in [
            json!({}),
            json!({"access_token": ""}),
            json!({"access_token": 42}),
            json!({"access_token": "has space"}),
        ] {
            let (c, _f) = client(vec![response(200, body, &[])]);
            assert!(matches!(
                c.spotify_access_token("synthetic_123").await,
                Err(Error::InvalidResponse)
            ));
        }
    }

    #[tokio::test]
    async fn deletes_one_connection_with_the_expected_path() {
        let (c, f) = client(vec![response(204, json!(null), &[])]);
        c.delete_user_connection("github", "abc-1").await.unwrap();
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/users/@me/connections/github/abc-1"
        );
        assert_eq!(requests[0].1.method, "DELETE");
    }

    #[tokio::test]
    async fn rejects_an_unknown_type_or_an_unsafe_id_before_the_transport() {
        let (c, f) = client(vec![]);
        for kind in ["", "GitHub", "steam/../x", "notaservice"] {
            assert!(matches!(
                c.delete_user_connection(kind, "abc").await,
                Err(Error::InvalidName)
            ));
        }
        for id in ["", "a/b", "a b", "a?b", "a#b"] {
            assert!(matches!(
                c.delete_user_connection("github", id).await,
                Err(Error::InvalidId)
            ));
        }
        assert!(
            c.delete_user_connection("github", &"a".repeat(129))
                .await
                .is_err()
        );
        assert!(f.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn reads_an_authorize_url_for_an_addable_type() {
        let (c, f) = client(vec![response(
            200,
            json!({"url": "https://github.com/login/oauth/authorize?state=x"}),
            &[],
        )]);
        assert_eq!(
            c.connection_authorize_url("github").await.unwrap(),
            "https://github.com/login/oauth/authorize?state=x"
        );
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/connections/github/authorize"
        );
        assert_eq!(requests[0].1.method, "GET");
    }

    #[tokio::test]
    async fn authorization_is_refused_for_a_non_addable_type_before_the_transport() {
        let (c, f) = client(vec![]);
        for kind in ["", "domain", "instagram", "notaservice", "steam/../x"] {
            assert!(
                matches!(
                    c.connection_authorize_url(kind).await,
                    Err(Error::InvalidName)
                ),
                "{kind}"
            );
        }
        assert!(f.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_malformed_authorize_body_is_an_invalid_response() {
        for body in [
            json!({}),
            json!({"url": ""}),
            json!({"url": 42}),
            json!({"url": "http://github.com/login"}),
            json!({"url": "https://github.com/a b"}),
        ] {
            let (c, _f) = client(vec![response(200, body, &[])]);
            assert!(matches!(
                c.connection_authorize_url("github").await,
                Err(Error::InvalidResponse)
            ));
        }
    }

    #[tokio::test]
    async fn steam_and_spotify_connections_can_be_deleted() {
        // These types were missing from the documented set, so removing one of the two
        // seeded desktop connections used to be refused before the transport.
        let (c, f) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        c.delete_user_connection("steam", "7656119").await.unwrap();
        c.delete_user_connection("spotify", "spotify-user")
            .await
            .unwrap();
        let requests = f.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert!(
            requests[0]
                .1
                .url
                .ends_with("/users/@me/connections/steam/7656119")
        );
        assert!(
            requests[1]
                .1
                .url
                .ends_with("/users/@me/connections/spotify/spotify-user")
        );
    }
}
