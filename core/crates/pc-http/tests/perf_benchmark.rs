use pc_http::HttpClient;
use pc_transport::{Http, HttpHeader, HttpRequest, HttpResponse, TransportError};
use std::sync::Arc;
use std::time::Instant;

struct StaticHttp {
    body: Vec<u8>,
}

#[async_trait::async_trait]
impl Http for StaticHttp {
    async fn send(&self, _request: HttpRequest) -> Result<HttpResponse, TransportError> {
        Ok(HttpResponse {
            status: 200,
            headers: vec![
                HttpHeader {
                    name: "x-ratelimit-bucket".into(),
                    value: "bucket-msgs".into(),
                },
                HttpHeader {
                    name: "x-ratelimit-remaining".into(),
                    value: "4".into(),
                },
            ],
            body: self.body.clone(),
        })
    }
}

#[tokio::test]
async fn bench_http_200_ok_large_json_observe() {
    if std::env::var("PANECORD_PERF_BASELINE").as_deref() != Ok("1") {
        return;
    }
    // ~250 KiB realistic 50-message page JSON payload
    let messages: Vec<_> = (1..=50u64)
        .map(|i| {
            serde_json::json!({
                "id": (1_000_000 + i).to_string(),
                "channel_id": "123456789",
                "author": {
                    "id": "555",
                    "username": "alice",
                    "global_name": "Alice"
                },
                "content": "Lorem ipsum dolor sit amet ".repeat(150),
                "timestamp": "2026-11-09T10:00:00Z",
                "attachments": [],
                "embeds": [],
                "mentions": []
            })
        })
        .collect();
    let body = serde_json::to_vec(&messages).unwrap();
    let client = HttpClient::new(Arc::new(StaticHttp { body }), "token".into());

    let start = Instant::now();
    let mut total = 0usize;
    for _ in 0..200 {
        total += client.messages(123456789, None, 50).await.unwrap().len();
    }
    let elapsed = start.elapsed();
    assert_eq!(total, 200 * 50);
    println!(
        "RUST_BENCH pc_http get_messages_200x50_ms={:.3}",
        elapsed.as_secs_f64() * 1000.0
    );
}
