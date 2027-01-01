use crate::*;

/// Profile artwork a product contains, resolved to CDN addresses like an equipped one.
#[derive(uniffi::Enum)]
pub enum CatalogCosmeticView {
    Decoration {
        decoration: AvatarDecorationView,
    },
    Nameplate {
        nameplate: NameplateView,
    },
    /// `profile_effect` reads the layers for this SKU.
    Effect {
        sku: u64,
        preview_url: Option<String>,
    },
}

/// Applies the checks an equipped cosmetic goes through, so an unusable asset is dropped.
fn project_cosmetic(value: pc_http::catalog::CatalogCosmetic) -> Option<CatalogCosmeticView> {
    match value {
        pc_http::catalog::CatalogCosmetic::Decoration { sku, asset } => {
            project_decoration(&pc_account::AvatarDecoration {
                asset,
                sku: sku.to_string(),
                expires_at: None,
            })
            .map(|decoration| CatalogCosmeticView::Decoration { decoration })
        }
        pc_http::catalog::CatalogCosmetic::Nameplate(plate) => {
            wire_nameplate(&plate).map(|nameplate| CatalogCosmeticView::Nameplate { nameplate })
        }
        pc_http::catalog::CatalogCosmetic::Effect { sku, preview } => {
            Some(CatalogCosmeticView::Effect {
                sku,
                preview_url: preview,
            })
        }
    }
}

#[derive(uniffi::Record)]
pub struct ShopItemView {
    pub id: u64,
    pub name: String,
    pub summary: String,
    pub cosmetics: Vec<CatalogCosmeticView>,
}

#[derive(uniffi::Record)]
pub struct ShopCollectionView {
    pub id: u64,
    pub name: String,
    pub summary: String,
    pub banner_url: Option<String>,
    pub items: Vec<ShopItemView>,
}

#[derive(uniffi::Record)]
pub struct QuestView {
    pub id: u64,
    pub name: String,
    pub game: String,
    pub reward: Option<String>,
    pub orbs: Option<u64>,
    pub expires_at: Option<String>,
    pub percent: Option<u8>,
    pub completed: bool,
    pub claimed: bool,
}

/// Read-only. `None` means Discord has no such page for this account or changed its
/// shape; a thrown error is worth retrying.
#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    pub async fn shop_collections(&self) -> Result<Option<Vec<ShopCollectionView>>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let rows = rest
                .shop_collections()
                .await
                .map_err(|error| rest_error(error, &changes))?;
            Ok(rows.map(|rows| {
                rows.into_iter()
                    .map(|row| ShopCollectionView {
                        id: row.id,
                        name: row.name,
                        summary: row.summary,
                        banner_url: row.banner,
                        items: row
                            .items
                            .into_iter()
                            .map(|item| ShopItemView {
                                id: item.id,
                                name: item.name,
                                summary: item.summary,
                                cosmetics: item
                                    .cosmetics
                                    .into_iter()
                                    .filter_map(project_cosmetic)
                                    .collect(),
                            })
                            .collect(),
                    })
                    .collect()
            }))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn current_quests(&self) -> Result<Option<Vec<QuestView>>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let rows = rest
                .current_quests()
                .await
                .map_err(|error| rest_error(error, &changes))?;
            Ok(rows.map(|rows| {
                rows.into_iter()
                    .map(|row| QuestView {
                        id: row.id,
                        name: row.name,
                        game: row.game,
                        reward: row.reward,
                        orbs: row.orbs,
                        expires_at: row.expires_at,
                        percent: row.percent,
                        completed: row.completed,
                        claimed: row.claimed,
                    })
                    .collect()
            }))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn orbs_balance(&self) -> Result<Option<u64>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.orbs_balance()
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}
