use crate::*;

#[derive(uniffi::Record)]
pub struct GifSearchItem {
    pub id: String,
    pub title: String,
    pub url: String,
    pub preview_url: Option<String>,
    pub source: Option<String>,
    pub width: u32,
    pub height: u32,
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    pub async fn search_gifs(
        &self,
        query: Option<String>,
        locale: String,
    ) -> Result<Vec<GifSearchItem>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let rows = match query {
                Some(query) => rest.search_gifs(&query, &locale).await,
                None => rest.trending_gifs(&locale).await,
            };
            rows.map(|rows| {
                rows.into_iter()
                    .map(|row| GifSearchItem {
                        id: row.id,
                        title: row.title,
                        url: row.url,
                        preview_url: row.preview_url,
                        source: row.source,
                        width: row.width,
                        height: row.height,
                    })
                    .collect()
            })
            .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}
