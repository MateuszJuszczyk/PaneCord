//! Discord's public desktop game registry, projected to macOS application matches.
use crate::{Error, HttpClient, RequestIdentity, ResponsePolicy};
use serde::Deserialize;
use std::collections::{HashMap, HashSet};

pub(crate) const ROUTE: &str = "/applications/detectable";
pub(crate) const MAX_BYTES: usize = 32 * 1024 * 1024;

#[derive(Deserialize)]
struct Game {
    name: String,
    #[serde(default)]
    executables: Vec<Executable>,
}

#[derive(Deserialize)]
struct Executable {
    name: String,
    os: String,
    #[serde(default)]
    is_launcher: bool,
}

fn bundle_rule(exe: Executable) -> Option<String> {
    if exe.os != "darwin" || exe.is_launcher || exe.name.len() > 512 {
        return None;
    }
    let path = exe.name.to_lowercase();
    if path
        .chars()
        .any(|c| c.is_control() || matches!(c, '>' | '*' | '?' | '\\'))
        || path.split('/').any(|p| matches!(p, "" | "." | ".."))
        || !(path.ends_with(".app") || path.contains(".app/contents/macos/"))
    {
        return None;
    }
    Some(path)
}

impl HttpClient {
    pub async fn mac_game_catalog(&self) -> Result<HashMap<String, String>, Error> {
        let games: Vec<Game> = self
            .request_with_retry_policy(
                "GET",
                ROUTE.into(),
                None,
                "application/json",
                ResponsePolicy::Once,
                RequestIdentity::Anonymous,
                None,
            )
            .await?;
        let mut names = HashMap::new();
        let mut ambiguous = HashSet::new();
        for game in games {
            let name = game.name.trim();
            if name.is_empty()
                || name.chars().count() > 128
                || name.contains(['/', '\\'])
                || name.chars().any(char::is_control)
            {
                continue;
            }
            for rule in game.executables.into_iter().filter_map(bundle_rule) {
                if let Some(other) = names.insert(rule.clone(), name.to_owned())
                    && other != name
                {
                    ambiguous.insert(rule);
                }
            }
        }
        names.retain(|rule, _| !ambiguous.contains(rule));
        Ok(names)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    #[tokio::test]
    async fn anonymous_lookup_retains_unambiguous_mac_bundle_paths_only() {
        let (client, http) = client(vec![response(
            200,
            json!([
                {"name":"Quest","executables":[
                    {"os":"darwin","name":"Folder/Quest.app"}, {"os":"darwin","name":"Generic.app"},
                    {"os":"darwin","name":">java"}, {"os":"darwin","name":"launcher.app","is_launcher":true},
                    {"os":"win32","name":"wrong.app"}, {"os":"darwin","name":"../wrong.app"}]},
                {"name":"Second","executables":[{"os":"darwin","name":"generic.app"}]}
            ]),
            &[],
        )]);
        assert_eq!(
            client.mac_game_catalog().await.unwrap(),
            HashMap::from([("folder/quest.app".into(), "Quest".into())])
        );
        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert!(requests[0].1.url.ends_with(ROUTE));
        assert!(requests[0].1.headers.is_empty());
    }
}
