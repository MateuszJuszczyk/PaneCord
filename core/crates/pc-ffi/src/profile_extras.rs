//! Profile boards, per-server profile editing and friend nicknames.

use crate::{CoreError, PaneClient, asset_hash, rest_error, rt};
use pc_http::profile_extras::{BoardKind, BoardWidget, GameInfo, ServerProfilePatch};

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ProfileBoardKindView {
    Favorite,
    Rotation,
    Played,
    Wishlist,
}
impl From<BoardKind> for ProfileBoardKindView {
    fn from(kind: BoardKind) -> Self {
        match kind {
            BoardKind::Favorite => Self::Favorite,
            BoardKind::Rotation => Self::Rotation,
            BoardKind::Played => Self::Played,
            BoardKind::Wishlist => Self::Wishlist,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProfileBoardGameView {
    pub game_id: u64,
    pub comment: Option<String>,
    pub tags: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProfileBoardView {
    pub kind: ProfileBoardKindView,
    pub games: Vec<ProfileBoardGameView>,
}

pub(crate) fn project_board(widgets: &[serde_json::Value]) -> Vec<ProfileBoardView> {
    pc_http::profile_extras::parse_board(widgets)
        .into_iter()
        .map(|BoardWidget { kind, games }| ProfileBoardView {
            kind: kind.into(),
            games: games
                .into_iter()
                .map(|game| ProfileBoardGameView {
                    game_id: game.game_id,
                    comment: game.comment,
                    tags: game.tags,
                })
                .collect(),
        })
        .collect()
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GameInfoView {
    pub id: u64,
    pub name: String,
    pub icon_url: Option<String>,
    pub cover_url: Option<String>,
}
impl From<GameInfo> for GameInfoView {
    fn from(game: GameInfo) -> Self {
        Self {
            id: game.id,
            name: game.name,
            icon_url: game.icon_url,
            cover_url: game.cover_url,
        }
    }
}

/// One change to a field that may be set or cleared.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ServerProfileFieldChange {
    /// Text for a nickname, or a `data:image/...;base64,` URI for an avatar or banner.
    Set {
        value: String,
    },
    Clear,
}
impl ServerProfileFieldChange {
    fn into_wire(self) -> Option<String> {
        match self {
            Self::Set { value } => Some(value),
            Self::Clear => None,
        }
    }
}

#[derive(Clone, Debug, Default, uniffi::Record)]
pub struct ServerProfilePatchView {
    pub nick: Option<ServerProfileFieldChange>,
    pub avatar: Option<ServerProfileFieldChange>,
    pub banner: Option<ServerProfileFieldChange>,
    pub bio: Option<String>,
    pub pronouns: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ServerProfileView {
    pub nick: Option<String>,
    pub bio: String,
    pub pronouns: String,
    pub avatar_url: Option<String>,
    pub banner_url: Option<String>,
}

fn project_server_profile(
    profile: pc_http::profile_extras::ServerProfile,
    user: u64,
    guild: u64,
) -> ServerProfileView {
    ServerProfileView {
        nick: profile.nick,
        bio: profile.bio,
        pronouns: profile.pronouns,
        avatar_url: profile.avatar.filter(|hash| asset_hash(hash)).map(|hash| {
            format!("https://cdn.discordapp.com/guilds/{guild}/users/{user}/avatars/{hash}.webp?size=256")
        }),
        banner_url: profile.banner.filter(|hash| asset_hash(hash)).map(|hash| {
            format!("https://cdn.discordapp.com/guilds/{guild}/users/{user}/banners/{hash}.webp?size=600")
        }),
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Names and artwork for the games on a profile board (at most 24 per call).
    pub async fn profile_games(&self, ids: Vec<u64>) -> Result<Vec<GameInfoView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.games(&ids)
                .await
                .map(|games| games.into_iter().map(Into::into).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// The signed-in account's own profile in one server.
    pub async fn own_server_profile(&self, guild: u64) -> Result<ServerProfileView, CoreError> {
        let rest = self.rest_client()?;
        let user = self.navigation.user_id().ok_or(CoreError::Cancelled)?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.own_server_profile(user, guild)
                .await
                .map(|profile| project_server_profile(profile, user, guild))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Edits the account's own server profile and returns what the service stored.
    pub async fn modify_own_server_profile(
        &self,
        guild: u64,
        patch: ServerProfilePatchView,
    ) -> Result<ServerProfileView, CoreError> {
        let rest = self.rest_client()?;
        let user = self.navigation.user_id().ok_or(CoreError::Cancelled)?;
        let changes = self.hub.clone();
        let patch = ServerProfilePatch {
            nick: patch.nick.map(ServerProfileFieldChange::into_wire),
            avatar: patch.avatar.map(ServerProfileFieldChange::into_wire),
            banner: patch.banner.map(ServerProfileFieldChange::into_wire),
            bio: patch.bio,
            pronouns: patch.pronouns,
        };
        rt().spawn(async move {
            rest.modify_own_server_profile(user, guild, patch)
                .await
                .map(|profile| project_server_profile(profile, user, guild))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Gives a friend a private nickname, or clears it when `nickname` is `None`.
    pub async fn set_friend_nickname(
        &self,
        user: u64,
        nickname: Option<String>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_friend_nickname(user, nickname)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_board_projects_in_wire_order_with_kinds() {
        let board = project_board(&[
            json!({"data":{"type":"current_games","games":[{"game_id":"5","tags":["co_op"]}]}}),
            json!({"data":{"type":"favorite_games","games":[{"game_id":"6","comment":"hi"}]}}),
        ]);
        assert_eq!(board.len(), 2);
        assert_eq!(board[0].kind, ProfileBoardKindView::Rotation);
        assert_eq!(board[0].games[0].tags, vec!["co_op"]);
        assert_eq!(board[1].games[0].comment.as_deref(), Some("hi"));
    }

    #[test]
    fn a_server_profile_projects_cdn_urls_for_valid_hashes_only() {
        let view = project_server_profile(
            pc_http::profile_extras::ServerProfile {
                nick: Some("Nick".into()),
                avatar: Some("abc".into()),
                banner: Some("../bad".into()),
                ..Default::default()
            },
            1,
            2,
        );
        assert_eq!(
            view.avatar_url.as_deref(),
            Some("https://cdn.discordapp.com/guilds/2/users/1/avatars/abc.webp?size=256")
        );
        assert_eq!(view.banner_url, None);
    }
}
