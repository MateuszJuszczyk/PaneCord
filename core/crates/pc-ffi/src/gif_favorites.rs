use crate::{CoreError, PaneClient, rest_error};
use pc_http::gif_favorites::GifFavorite;

#[derive(uniffi::Record)]
pub struct GifFavoriteItem {
    pub url: String,
    pub source: String,
    pub width: u32,
    pub height: u32,
}

#[derive(uniffi::Record)]
pub struct GifFavoriteChange {
    pub version: u32,
    pub item: GifFavoriteItem,
    pub saved: bool,
}

#[derive(uniffi::Record)]
pub struct GifFavoriteCollection {
    pub version: u32,
    pub items: Vec<GifFavoriteItem>,
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    pub async fn account_gif_favorites(
        &self,
        user: u64,
        change: Option<GifFavoriteChange>,
    ) -> Result<GifFavoriteCollection, CoreError> {
        let rest = self.rest_client()?;
        if user == 0 || self.navigation.user_id() != Some(user) {
            return Err(CoreError::Cancelled);
        }
        let result = if let Some(change) = change {
            let item = GifFavorite {
                url: change.item.url,
                source: change.item.source,
                width: change.item.width,
                height: change.item.height,
            };
            rest.set_gif_favorite(change.version, &item, change.saved)
                .await
        } else {
            rest.gif_favorites().await
        };
        let result = result.map_err(|error| rest_error(error, &self.hub))?;
        Ok(GifFavoriteCollection {
            version: result.version,
            items: result
                .entries
                .into_iter()
                .map(|item| GifFavoriteItem {
                    url: item.url,
                    source: item.source,
                    width: item.width,
                    height: item.height,
                })
                .collect(),
        })
    }
}
