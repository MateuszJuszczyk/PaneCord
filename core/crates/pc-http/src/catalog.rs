//! Read-only Shop, Quest and Orbs reads. Only `GET` requests live here: buying,
//! claiming and enrolling happen on discord.com and have no route in this app.
//!
//! These routes are undocumented for third parties, so a missing route or an
//! unfamiliar payload is `None` ("not available"), never a failure.

use crate::{Error, HttpClient, RequestIdentity, ResponsePolicy};
use serde_json::Value;

const SHOP_ROUTE: &str = "/collectibles-categories/v2?include_bundles=true";
const QUESTS_ROUTE: &str = "/quests/@me";
const ORBS_ROUTE: &str = "/users/@me/virtual-currency/balance";

/// The whole Shop arrives in one answer, so its budget is generous.
const SHOP_MAX_BYTES: usize = 8 * 1024 * 1024;
const QUESTS_MAX_BYTES: usize = 2 * 1024 * 1024;
const MAX_COLLECTIONS: usize = 100;
const MAX_ITEMS: usize = 100;
const MAX_QUESTS: usize = 100;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ShopItem {
    pub id: u64,
    pub name: String,
    pub summary: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ShopCollection {
    pub id: u64,
    pub name: String,
    pub summary: String,
    pub items: Vec<ShopItem>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Quest {
    pub id: u64,
    pub name: String,
    pub game: String,
    pub reward: Option<String>,
    pub orbs: Option<u64>,
    /// RFC 3339, as sent.
    pub expires_at: Option<String>,
    /// 0...100, `None` until the account has accepted the quest.
    pub percent: Option<u8>,
    pub completed: bool,
    pub claimed: bool,
}

fn id(value: &Value) -> Option<u64> {
    value.as_str()?.parse().ok().filter(|id| *id != 0)
}

fn text(value: &Value, limit: usize) -> String {
    value
        .as_str()
        .unwrap_or_default()
        .chars()
        .filter(|c| !c.is_control() || *c == '\n')
        .take(limit)
        .collect::<String>()
        .trim()
        .to_owned()
}

/// A list that had entries but none we understand has changed shape.
fn understood<T>(raw: &[Value], rows: Vec<T>) -> Option<Vec<T>> {
    (raw.is_empty() || !rows.is_empty()).then_some(rows)
}

fn shop(body: &Value) -> Option<Vec<ShopCollection>> {
    let raw = body.get("categories").unwrap_or(body).as_array()?;
    let rows = raw
        .iter()
        .filter_map(|category| {
            let products = category["products"].as_array()?;
            let items = products
                .iter()
                .filter_map(|product| {
                    let name = text(&product["name"], 100);
                    Some(ShopItem {
                        id: id(&product["sku_id"])?,
                        name: (!name.is_empty()).then_some(name)?,
                        summary: summary(product),
                    })
                })
                .take(MAX_ITEMS)
                .collect();
            let name = text(&category["name"], 100);
            Some(ShopCollection {
                id: id(&category["sku_id"])?,
                name: (!name.is_empty()).then_some(name)?,
                summary: text(&category["summary"], 300),
                items: understood(products, items)?,
            })
        })
        .take(MAX_COLLECTIONS)
        .collect();
    understood(raw, rows)
}

/// A bundle's summary is a template: `{joinedItems}` stands for the names of its products. One
/// that cannot be filled in is left out rather than shown as code.
fn summary(product: &Value) -> String {
    const JOINED_ITEMS: &str = "{joinedItems}";
    const MAX_BUNDLED: usize = 16;
    let summary = text(&product["summary"], 300);
    if !summary.contains(JOINED_ITEMS) {
        return summary;
    }
    let names: Vec<_> = product["bundled_products"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|product| text(&product["name"], 100))
        .filter(|name| !name.is_empty())
        .take(MAX_BUNDLED)
        .collect();
    if names.is_empty() {
        return String::new();
    }
    summary.replace(JOINED_ITEMS, &names.join(", "))
}

/// Progress across the tasks: any one of them completes an `or` quest, an `and`
/// quest needs all of them.
fn percent(tasks: &Value, join: &Value, progress: &Value) -> Option<u8> {
    let shares: Vec<f64> = tasks
        .as_object()?
        .iter()
        .filter_map(|(key, task)| {
            let target = task["target"].as_f64().filter(|target| *target > 0.0)?;
            let value = progress[key]["value"].as_f64().unwrap_or(0.0);
            Some((value / target).clamp(0.0, 1.0))
        })
        .collect();
    if shares.is_empty() {
        return None;
    }
    let share = if join.as_str() == Some("and") {
        shares.iter().sum::<f64>() / shares.len() as f64
    } else {
        shares.iter().copied().fold(0.0, f64::max)
    };
    Some((share * 100.0).floor() as u8)
}

fn quest(value: &Value) -> Option<Quest> {
    let config = &value["config"];
    let name = text(&config["messages"]["quest_name"], 100);
    let status = &value["user_status"];
    let reward = &config["rewards_config"]["rewards"][0];
    let reward_name = text(&reward["messages"]["name"], 100);
    let tasks = config
        .get("task_config_v2")
        .filter(|tasks| tasks.is_object())
        .unwrap_or(&config["task_config"]);
    let completed = status["completed_at"].is_string();
    Some(Quest {
        id: id(&value["id"])?,
        name: (!name.is_empty()).then_some(name)?,
        game: text(&config["messages"]["game_title"], 100),
        reward: (!reward_name.is_empty()).then_some(reward_name),
        orbs: reward["orb_quantity"].as_u64().filter(|orbs| *orbs > 0),
        expires_at: config["expires_at"]
            .as_str()
            .map(|_| text(&config["expires_at"], 40)),
        percent: if completed {
            Some(100)
        } else if status["enrolled_at"].is_string() {
            percent(
                &tasks["tasks"],
                &tasks["join_operator"],
                &status["progress"],
            )
        } else {
            None
        },
        completed,
        claimed: status["claimed_at"].is_string(),
    })
}

fn quests(body: &Value) -> Option<Vec<Quest>> {
    let raw = body["quests"].as_array()?;
    understood(raw, raw.iter().filter_map(quest).take(MAX_QUESTS).collect())
}

impl HttpClient {
    async fn catalog_read(&self, route: &str, max: usize) -> Result<Option<Value>, Error> {
        let result = self
            .request_with_retry_policy(
                "GET",
                route.to_owned(),
                None,
                "application/json",
                ResponsePolicy::BoundedOnce(max),
                RequestIdentity::Account(None),
                None,
            )
            .await;
        match result {
            Ok(value) => Ok(Some(value)),
            Err(Error::Http {
                status: 403 | 404, ..
            })
            | Err(Error::InvalidResponse | Error::ResponseTooLarge) => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub async fn shop_collections(&self) -> Result<Option<Vec<ShopCollection>>, Error> {
        let body = self.catalog_read(SHOP_ROUTE, SHOP_MAX_BYTES).await?;
        Ok(body.as_ref().and_then(shop))
    }

    pub async fn current_quests(&self) -> Result<Option<Vec<Quest>>, Error> {
        let body = self.catalog_read(QUESTS_ROUTE, QUESTS_MAX_BYTES).await?;
        Ok(body.as_ref().and_then(quests))
    }

    pub async fn orbs_balance(&self) -> Result<Option<u64>, Error> {
        let body = self.catalog_read(ORBS_ROUTE, 64 * 1024).await?;
        Ok(body.and_then(|body| body["balance"].as_u64()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    #[tokio::test]
    async fn the_three_reads_are_gets_and_keep_only_what_they_understand() {
        let (client, transport) = client(vec![
            response(
                200,
                json!({"categories": [
                    {"sku_id": "10", "name": "Fantasy", "summary": "Swords", "products": [
                        {"sku_id": "11", "name": "Halo", "summary": "Gold"},
                        {"sku_id": "x", "name": "Broken"}
                    ]},
                    {"name": "No id", "products": []}
                ]}),
                &[],
            ),
            response(
                200,
                json!({"quests": [
                    {"id": "20", "config": {
                        "expires_at": "2027-01-01T00:00:00+00:00",
                        "messages": {"quest_name": "Play", "game_title": "Game"},
                        "task_config_v2": {"join_operator": "or", "tasks": {
                            "PLAY_ON_DESKTOP": {"target": 900},
                            "WATCH_VIDEO": {"target": 60}
                        }},
                        "rewards_config": {"rewards": [{"orb_quantity": 700, "messages": {"name": "700 Orbs"}}]}
                    }, "user_status": {
                        "enrolled_at": "2026-12-01T00:00:00+00:00",
                        "completed_at": null,
                        "progress": {"PLAY_ON_DESKTOP": {"value": 450}}
                    }},
                    {"id": "21", "config": {"messages": {"quest_name": "Untouched"}}, "user_status": null}
                ]}),
                &[],
            ),
            response(200, json!({"balance": 1200}), &[]),
        ]);
        let shop = client.shop_collections().await.unwrap().unwrap();
        assert_eq!(shop.len(), 1);
        assert_eq!(
            shop[0].items,
            [ShopItem {
                id: 11,
                name: "Halo".into(),
                summary: "Gold".into()
            }]
        );
        let quests = client.current_quests().await.unwrap().unwrap();
        assert_eq!(quests.len(), 2);
        assert_eq!(quests[0].percent, Some(50));
        assert_eq!(quests[0].orbs, Some(700));
        assert_eq!(quests[0].reward.as_deref(), Some("700 Orbs"));
        assert!(!quests[0].completed && !quests[0].claimed);
        assert_eq!(quests[1].percent, None);
        assert_eq!(client.orbs_balance().await.unwrap(), Some(1200));

        let requests = transport.requests.lock().unwrap();
        assert!(
            requests
                .iter()
                .all(|(_, request)| request.method == "GET" && request.body.is_none())
        );
        assert_eq!(
            requests
                .iter()
                .map(|(_, r)| r.url.as_str())
                .collect::<Vec<_>>(),
            [
                "https://discord.com/api/v9/collectibles-categories/v2?include_bundles=true",
                "https://discord.com/api/v9/quests/@me",
                "https://discord.com/api/v9/users/@me/virtual-currency/balance",
            ]
        );
    }

    #[test]
    fn a_null_new_task_config_falls_back_to_the_old_one() {
        let row = json!({"id": "1", "config": {
            "messages": {"quest_name": "Old"},
            "task_config_v2": null,
            "task_config": {"tasks": {"PLAY_ON_DESKTOP": {"target": 10}}}
        }, "user_status": {
            "enrolled_at": "2026-12-01T00:00:00+00:00",
            "progress": {"PLAY_ON_DESKTOP": {"value": 5}}
        }});
        assert_eq!(quest(&row).unwrap().percent, Some(50));
    }

    #[tokio::test]
    async fn a_missing_route_or_a_changed_shape_is_unavailable_not_an_error() {
        for answer in [
            response(404, json!({"message": "404: Not Found"}), &[]),
            response(403, json!({"message": "Missing Access"}), &[]),
            response(200, json!({"something": "else"}), &[]),
            response(200, json!("soon"), &[]),
        ] {
            let (client, _) = client(vec![answer.clone(), answer.clone(), answer]);
            assert_eq!(client.shop_collections().await.unwrap(), None);
            assert_eq!(client.current_quests().await.unwrap(), None);
            assert_eq!(client.orbs_balance().await.unwrap(), None);
        }
    }

    #[tokio::test]
    async fn entries_nobody_understands_are_unavailable_and_an_empty_list_is_empty() {
        let (client, _) = client(vec![
            response(200, json!({"categories": [{"title": "renamed"}]}), &[]),
            response(200, json!({"quests": [{"quest": 1}]}), &[]),
            response(200, json!({"categories": []}), &[]),
            response(200, json!({"quests": []}), &[]),
        ]);
        assert_eq!(client.shop_collections().await.unwrap(), None);
        assert_eq!(client.current_quests().await.unwrap(), None);
        assert_eq!(client.shop_collections().await.unwrap(), Some(vec![]));
        assert_eq!(client.current_quests().await.unwrap(), Some(vec![]));
    }

    #[tokio::test]
    async fn an_outage_stays_an_error_so_the_screen_can_offer_a_retry() {
        let (client, _) = client(vec![response(500, json!({}), &[])]);
        assert!(matches!(
            client.shop_collections().await,
            Err(Error::Http { status: 500, .. })
        ));
    }

    #[test]
    fn a_bundle_summary_names_its_products_and_never_shows_the_template() {
        let bundle = json!({
            "summary": "{joinedItems}",
            "bundled_products": [{"name": "Halo"}, {"name": ""}, {"name": "Glow"}]
        });
        assert_eq!(summary(&bundle), "Halo, Glow");
        assert_eq!(summary(&json!({"summary": "Includes {joinedItems}"})), "");
        let plain = json!({"summary": "Give your avatar a new look."});
        assert_eq!(summary(&plain), "Give your avatar a new look.");
    }
}
