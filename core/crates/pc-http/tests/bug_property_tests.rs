use pc_http::{Error, HttpClient, MAX_ATTACHMENTS, MAX_BULK_DELETE, UploadAttachment};
use pc_transport::{Http, HttpHeader, HttpRequest, HttpResponse, TransportError};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

struct QueueHttp {
    responses: Mutex<VecDeque<HttpResponse>>,
}

#[async_trait::async_trait]
impl Http for QueueHttp {
    async fn send(&self, _request: HttpRequest) -> Result<HttpResponse, TransportError> {
        Ok(self
            .responses
            .lock()
            .unwrap()
            .pop_front()
            .unwrap_or(HttpResponse {
                status: 200,
                headers: vec![],
                body: b"[]".to_vec(),
            }))
    }
}

/// Property test for commit `838058c4` (bound HTTP limiter state and pause repeated invalid requests).
#[tokio::test]
async fn prop_838058c4_invalid_request_breaker_trips_at_100() {
    let mut responses = VecDeque::new();
    for _ in 0..105 {
        responses.push_back(HttpResponse {
            status: 403,
            headers: vec![],
            body: br#"{"message":"Forbidden","code":50013}"#.to_vec(),
        });
    }
    let transport = Arc::new(QueueHttp {
        responses: Mutex::new(responses),
    });
    let client = HttpClient::new(transport.clone(), "tok".into());
    for i in 1..=100u64 {
        let err = client.messages(i, None, 10).await.unwrap_err();
        assert!(matches!(err, Error::Http { status: 403, .. }));
    }
    // 101st request MUST be locally rate-limited BEFORE touching transport!
    let remaining_before = transport.responses.lock().unwrap().len();
    let err = client.messages(999, None, 10).await.unwrap_err();
    assert!(matches!(err, Error::RateLimited { global: true, .. }));
    assert_eq!(transport.responses.lock().unwrap().len(), remaining_before);
}

/// Property test for commit `b4e43762` (validation boundaries on bulk delete, limits, attachments).
#[tokio::test]
async fn prop_b4e43762_rest_input_validation_boundaries() {
    let transport = Arc::new(QueueHttp {
        responses: Mutex::new(VecDeque::new()),
    });
    let client = HttpClient::new(transport, "tok".into());

    // Bulk delete requires 2..=MAX_BULK_DELETE distinct non-zero message IDs.
    assert!(matches!(
        client.bulk_delete_messages(1, &[]).await,
        Err(Error::InvalidBulkDelete)
    ));
    assert!(matches!(
        client.bulk_delete_messages(1, &[10]).await,
        Err(Error::InvalidBulkDelete)
    ));
    assert!(matches!(
        client.bulk_delete_messages(1, &[10, 10]).await,
        Err(Error::InvalidBulkDelete)
    ));
    let too_many: Vec<u64> = (1..=(MAX_BULK_DELETE as u64 + 1)).collect();
    assert!(matches!(
        client.bulk_delete_messages(1, &too_many).await,
        Err(Error::InvalidBulkDelete)
    ));

    // Message limit must be 1..=100.
    assert!(matches!(
        client.messages(1, None, 0).await,
        Err(Error::InvalidLimit)
    ));
    assert!(matches!(
        client.messages(1, None, 101).await,
        Err(Error::InvalidLimit)
    ));

    // Attachment filename rejects path separators, quotes, control chars; count rejects 0 or > MAX_ATTACHMENTS.
    for bad_name in [
        "",
        "a/b.png",
        "a\\b.png",
        "a\"b.png",
        "bad\r\n.png",
        "bad\0.png",
    ] {
        let err = client
            .send_message_with_attachments(
                1,
                "hi".into(),
                "nonce-1".into(),
                None,
                vec![UploadAttachment {
                    filename: bad_name.into(),
                    bytes: vec![1, 2, 3],
                    duration_secs: None,
                    waveform: None,
                }],
                false,
                false,
            )
            .await
            .unwrap_err();
        assert!(
            matches!(err, Error::InvalidAttachmentFilename),
            "must reject filename {bad_name:?}, got {err:?}"
        );
    }
    let too_many_files: Vec<UploadAttachment> = (0..=MAX_ATTACHMENTS)
        .map(|i| UploadAttachment {
            filename: format!("f{i}.txt"),
            bytes: vec![b'a'],
            duration_secs: None,
            waveform: None,
        })
        .collect();
    assert!(matches!(
        client
            .send_message_with_attachments(
                1,
                "hi".into(),
                "nonce-2".into(),
                None,
                too_many_files,
                false,
                false,
            )
            .await,
        Err(Error::InvalidAttachmentCount)
    ));
    let _ = HttpHeader {
        name: String::new(),
        value: String::new(),
    };
}
