use crate::{Error, HttpClient, RequestIdentity, ResponsePolicy, encode_query};
use std::collections::HashSet;
use url::Url;

pub struct GifResult {
    pub id: String,
    pub title: String,
    pub url: String,
    pub preview_url: Option<String>,
    pub source: Option<String>,
    pub width: u32,
    pub height: u32,
}

fn https_url(value: &serde_json::Value, hosts: &[&str]) -> Option<String> {
    let raw = value.as_str().filter(|s| s.len() <= 2048)?;
    let url = Url::parse(raw).ok()?;
    (url.scheme() == "https"
        && url.username().is_empty()
        && url.password().is_none()
        && url.port().is_none()
        && hosts.contains(&url.host_str()?))
    .then(|| url.to_string())
}

impl HttpClient {
    pub async fn search_gifs(&self, query: &str, locale: &str) -> Result<Vec<GifResult>, Error> {
        let query = query.trim();
        if query.is_empty() || query.chars().count() > 100 || query.chars().any(char::is_control) {
            return Err(Error::InvalidName);
        }
        self.gif_results(format!("/gifs/search?q={}&", encode_query(query)), locale)
            .await
    }

    pub async fn trending_gifs(&self, locale: &str) -> Result<Vec<GifResult>, Error> {
        self.gif_results("/gifs/trending-gifs?".into(), locale)
            .await
    }

    async fn gif_results(&self, route: String, locale: &str) -> Result<Vec<GifResult>, Error> {
        let locale = if !locale.is_empty()
            && locale.len() <= 35
            && locale
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'-')
        {
            locale
        } else {
            "en-US"
        };
        let path = format!("{route}limit=20&media_format=tinygif&provider=klipy&locale={locale}");
        let entries: Vec<serde_json::Value> = self
            .request_with_retry_policy(
                "GET",
                path,
                None,
                "application/json",
                ResponsePolicy::Once,
                RequestIdentity::Anonymous,
                None,
            )
            .await?;
        let mut ids = HashSet::new();
        Ok(entries
            .iter()
            .filter_map(|entry| {
                let id = entry["id"]
                    .as_str()
                    .filter(|s| !s.is_empty() && s.len() <= 256)?;
                let url = https_url(
                    &entry["url"],
                    &[
                        "klipy.com",
                        "www.klipy.com",
                        "tenor.com",
                        "www.tenor.com",
                        "giphy.com",
                        "www.giphy.com",
                    ],
                )?;
                if !ids.insert(id) {
                    return None;
                }
                let title = entry["title"]
                    .as_str()
                    .unwrap_or_default()
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(160)
                    .collect();
                let preview_url = https_url(
                    &entry["preview"],
                    &["static.klipy.com", "media.tenor.com", "media.giphy.com"],
                );
                Some(GifResult {
                    id: id.into(),
                    title,
                    url,
                    source: ["src", "gif_src", "preview"]
                        .iter()
                        .filter_map(|key| entry[key].as_str())
                        .find(|raw| crate::gif_favorites::media_format(raw).is_some())
                        .map(str::to_owned),
                    width: entry["width"]
                        .as_u64()
                        .and_then(|v| u32::try_from(v).ok())
                        .unwrap_or_default(),
                    height: entry["height"]
                        .as_u64()
                        .and_then(|v| u32::try_from(v).ok())
                        .unwrap_or_default(),
                    preview_url,
                })
            })
            .take(20)
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    #[tokio::test]
    async fn search_encodes_the_query_without_account_headers_and_filters_results() {
        let row = json!({"id":"wave","title":"Wave","url":"https://klipy.com/gifs/wave","preview":"https://static.klipy.com/ii/wave.gif","src":"https://static2.klipy.com/ii/wave.webp","width":320,"height":160});
        let (client, transport) = client(vec![response(
            200,
            json!([row,row,{"id":"other","url":"https://example.com/gifs/other"}]),
            &[],
        )]);
        assert!(client.search_gifs("  ", "pl-PL").await.is_err());
        let results = client.search_gifs(" kot & pies ", "pl-PL").await.unwrap();
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].id, "wave");
        assert!(results[0].preview_url.is_some());
        assert_eq!(
            results[0].source.as_deref(),
            Some("https://static2.klipy.com/ii/wave.webp")
        );
        assert_eq!((results[0].width, results[0].height), (320, 160));
        let requests = transport.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert!(requests[0].1.headers.is_empty());
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/gifs/search?q=kot%20%26%20pies&limit=20&media_format=tinygif&provider=klipy&locale=pl-PL"
        );
    }

    #[tokio::test]
    async fn trending_reads_the_grid_without_account_headers() {
        let (client, transport) = client(vec![response(200, json!([]), &[])]);
        assert!(client.trending_gifs("pl").await.unwrap().is_empty());
        let requests = transport.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert!(requests[0].1.url.ends_with(
            "/gifs/trending-gifs?limit=20&media_format=tinygif&provider=klipy&locale=pl"
        ));
        assert!(requests[0].1.headers.is_empty());
    }
    #[tokio::test]
    async fn a_public_search_rejection_does_not_invalidate_the_account() {
        let (client, _) = client(vec![response(401, json!({}), &[])]);
        assert!(matches!(
            client.search_gifs("wave", "en-US").await,
            Err(Error::Http { status: 401, .. })
        ));
    }
}
