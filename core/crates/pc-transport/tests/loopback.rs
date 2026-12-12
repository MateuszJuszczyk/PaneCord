#![cfg(feature = "chromium")]

use futures_util::SinkExt;
use pc_transport::{HttpHeader, HttpRequest, TransportError, chromium_clients};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::time::{Duration, timeout};
use tokio_tungstenite::tungstenite::{Message, protocol::CloseFrame};

const WAIT: Duration = Duration::from_secs(5);

fn request(url: &str) -> HttpRequest {
    HttpRequest {
        method: "GET".into(),
        url: url.into(),
        headers: vec![HttpHeader {
            name: "X-Private".into(),
            value: "fixture".into(),
        }],
        body: None,
        timeout_ms: Some(2000),
        response_limit: None,
    }
}

async fn read_head(socket: &mut TcpStream) -> String {
    let mut head = Vec::new();
    while !head.ends_with(b"\r\n\r\n") {
        assert!(head.len() < 8192);
        head.push(socket.read_u8().await.unwrap());
    }
    String::from_utf8(head).unwrap()
}

#[tokio::test]
async fn manual_proxy_does_not_forward_private_requests_on_redirect() {
    let proxy = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let route = format!("http://{}", proxy.local_addr().unwrap());
    let (http, _) = chromium_clients(Some(&route), None, None).unwrap();
    let server = async {
        let (mut socket, _) = proxy.accept().await.unwrap();
        let head = read_head(&mut socket).await.to_lowercase();
        assert!(head.contains("x-private: fixture"));
        socket.write_all(b"HTTP/1.1 307 Temporary Redirect\r\nLocation: http://target.invalid/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await.unwrap();
        drop(socket);
        drop(proxy);
    };
    let (_, response) = timeout(WAIT, async {
        tokio::join!(server, http.send(request("http://origin.invalid/")))
    })
    .await
    .unwrap();
    assert_eq!(response.unwrap().status, 307);
}

async fn socks_tunnel(proxy: &TcpListener, host: &str) -> TcpStream {
    let (mut socket, _) = proxy.accept().await.unwrap();
    assert_eq!(socket.read_u8().await.unwrap(), 5);
    let mut methods = vec![0; socket.read_u8().await.unwrap() as usize];
    socket.read_exact(&mut methods).await.unwrap();
    assert!(methods.contains(&0));
    socket.write_all(&[5, 0]).await.unwrap();
    let mut head = [0; 5];
    socket.read_exact(&mut head).await.unwrap();
    assert_eq!(head, [5, 1, 0, 3, host.len() as u8]);
    let mut destination = vec![0; host.len()];
    socket.read_exact(&mut destination).await.unwrap();
    assert_eq!(destination, host.as_bytes());
    assert_eq!(socket.read_u16().await.unwrap(), 80);
    socket
        .write_all(&[5, 0, 0, 1, 127, 0, 0, 1, 0, 80])
        .await
        .unwrap();
    socket
}

#[tokio::test]
async fn ipv6_socks5h_resolves_http_and_websocket_hosts_remotely() {
    let proxy = TcpListener::bind("[::1]:0").await.unwrap();
    let route = format!("socks5h://{}", proxy.local_addr().unwrap());
    let (http, ws) = chromium_clients(Some(&route), None, None).unwrap();
    let server = async {
        let mut socket = socks_tunnel(&proxy, "origin.invalid").await;
        read_head(&mut socket).await;
        socket.write_all(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n2\r\nok\r\n0\r\n\r\n").await.unwrap();
        let socket = socks_tunnel(&proxy, "socket.invalid").await;
        let mut stream = tokio_tungstenite::accept_async(socket).await.unwrap();
        stream
            .send(Message::Close(Some(CloseFrame {
                code: 4001.into(),
                reason: "finished".into(),
            })))
            .await
            .unwrap();
    };
    let client = async {
        let response = http.send(request("http://origin.invalid/")).await.unwrap();
        assert_eq!(response.body, b"ok");
        let socket = ws.connect("ws://socket.invalid/", &[], 1024).await.unwrap();
        assert_eq!(
            socket.receive().await,
            Err(TransportError::Closed {
                code: 4001,
                reason: "finished".into()
            })
        );
    };
    timeout(WAIT, async { tokio::join!(server, client) })
        .await
        .unwrap();
}

#[tokio::test]
async fn native_defaults_do_not_replay_private_headers() {
    let source = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/", source.local_addr().unwrap());
    let server = async {
        let (mut socket, _) = source.accept().await.unwrap();
        read_head(&mut socket).await;
        socket.write_all(b"HTTP/1.1 302 Found\r\nLocation: /other\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await.unwrap();
        drop(source);
    };
    use pc_transport::{Http, NativeHttp};
    let client = NativeHttp::default();
    let (_, response) = timeout(WAIT, async {
        tokio::join!(server, client.send(request(&url)))
    })
    .await
    .unwrap();
    assert_eq!(response.unwrap().status, 302);
}

#[tokio::test]
async fn chromium_checks_chunked_body_at_the_actual_budget() {
    use pc_transport::MAX_HTTP_BODY_BYTES;
    let proxy = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let route = format!("http://{}", proxy.local_addr().unwrap());
    let (http, _) = chromium_clients(Some(&route), None, None).unwrap();
    let chunk = vec![b'x'; 0x100000];
    for extra in [false, true] {
        let server = async {
            let (mut socket, _) = proxy.accept().await.unwrap();
            read_head(&mut socket).await;
            socket
                .write_all(
                    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n",
                )
                .await
                .unwrap();
            for _ in 0..MAX_HTTP_BODY_BYTES / chunk.len() {
                socket.write_all(b"100000\r\n").await.unwrap();
                socket.write_all(&chunk).await.unwrap();
                socket.write_all(b"\r\n").await.unwrap();
            }
            let end: &[u8] = if extra {
                b"1\r\nx\r\n0\r\n\r\n"
            } else {
                b"0\r\n\r\n"
            };
            socket.write_all(end).await.unwrap();
        };
        let mut req = request("http://origin.invalid/");
        req.timeout_ms = Some(15000);
        let (_, response) = timeout(Duration::from_secs(20), async {
            tokio::join!(server, http.send(req))
        })
        .await
        .unwrap();
        if extra {
            assert!(matches!(response, Err(TransportError::TooLarge)));
        } else {
            assert_eq!(response.unwrap().body.len(), MAX_HTTP_BODY_BYTES);
        }
    }
}

#[tokio::test]
async fn cancelling_http_or_timing_out_releases_stalled_proxy_connections() {
    let proxy = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let route = format!("http://{}", proxy.local_addr().unwrap());
    let (http, _) = chromium_clients(Some(&route), None, None).unwrap();
    timeout(WAIT, async {
        for cancel in [true, false] {
            let client = http.clone();
            let mut req = request("http://origin.invalid/");
            if !cancel {
                req.timeout_ms = Some(500);
            }
            let task = tokio::spawn(async move { client.send(req).await });
            let (mut socket, _) = proxy.accept().await.unwrap();
            read_head(&mut socket).await;
            socket
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\npartial")
                .await
                .unwrap();
            if cancel {
                task.abort();
                assert!(task.await.unwrap_err().is_cancelled());
            } else {
                assert_eq!(task.await.unwrap(), Err(TransportError::Timeout));
            }
            match socket.read(&mut [0]).await {
                Ok(0) => {}
                Err(error) if error.kind() == std::io::ErrorKind::ConnectionReset => {}
                other => panic!("expected closed connection, got {other:?}"),
            }
        }
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn failed_manual_proxy_never_reaches_a_listening_origin() {
    let origin = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = origin.local_addr().unwrap();
    let proxy = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let route = format!("http://{}", proxy.local_addr().unwrap());
    let (http, ws) = chromium_clients(Some(&route), None, None).unwrap();
    drop(proxy);
    timeout(WAIT, async {
        tokio::select! {
            _ = origin.accept() => panic!("manual proxy bypassed"),
            _ = async {
                assert!(http.send(request(&format!("http://{addr}/"))).await.is_err());
                assert!(ws.connect(&format!("ws://{addr}/"), &[], 1024).await.is_err());
            } => {}
        }
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn per_operation_limit_at_and_one_byte_over_for_both_clients() {
    use pc_transport::{Http, MAX_HTTP_BODY_BYTES, NativeHttp};
    let server = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let route = format!("http://{}", server.local_addr().unwrap());
    let (chromium, _) = chromium_clients(Some(&route), None, None).unwrap();
    let native = NativeHttp::default();
    let mut req = request(&format!("{route}/"));
    req.response_limit = Some(u32::MAX);
    assert_eq!(req.body_limit(), MAX_HTTP_BODY_BYTES);
    for client in [&native as &dyn Http, chromium.as_ref()] {
        for limit in [3, 2] {
            req.response_limit = Some(limit);
            let serve = async {
                let (mut socket, _) = server.accept().await.unwrap();
                read_head(&mut socket).await;
                socket.write_all(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n2\r\nab\r\n1\r\nc\r\n0\r\n\r\n").await.unwrap();
            };
            let (_, result) = timeout(WAIT, async {
                tokio::join!(serve, client.send(req.clone()))
            })
            .await
            .unwrap();
            if limit == 3 {
                assert_eq!(result.unwrap().body, b"abc");
            } else {
                assert_eq!(result, Err(TransportError::TooLarge));
            }
        }
    }
}
