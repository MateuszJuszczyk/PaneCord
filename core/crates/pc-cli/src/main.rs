use clap::{Parser, Subcommand};
use pc_transport::{GatewaySocket, Http, HttpRequest, NativeHttp, NativeWs, WsConnector, WsFrame};
#[derive(Parser)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}
#[derive(Subcommand)]
enum Command {
    Version,
    HttpGet { url: String },
    GatewayProbe,
    AuthProbe,
}
#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    match Cli::parse().command {
        Command::Version => println!("{}", env!("CARGO_PKG_VERSION")),
        Command::HttpGet { url } => {
            let response = NativeHttp::default()
                .send(HttpRequest {
                    method: "GET".into(),
                    url,
                    headers: vec![],
                    body: None,
                    timeout_ms: None,
                    response_limit: None,
                })
                .await?;
            println!(
                "{}\n{}",
                response.status,
                String::from_utf8_lossy(&response.body[..response.body.len().min(200)])
            );
        }
        Command::AuthProbe => {
            let (tx, mut rx) = tokio::sync::mpsc::channel(4);
            let (stop, receiver) = tokio::sync::watch::channel(false);
            let task = tokio::spawn(pc_auth::run(
                std::sync::Arc::new(NativeWs),
                std::sync::Arc::new(NativeHttp::default()),
                tx,
                receiver,
            ));
            match rx.recv().await {
                Some(pc_auth::AuthEvent::QrCode { .. }) => {
                    println!("Remote authentication QR handshake succeeded")
                }
                _ => println!("Remote authentication ended before QR"),
            }
            let _ = stop.send(true);
            match task.await? {
                Err(pc_auth::AuthError::Cancelled) => {}
                Err(error) => return Err(Box::new(error) as Box<dyn std::error::Error>),
                Ok(_) => {}
            }
        }
        Command::GatewayProbe => {
            let conn = NativeWs
                .connect(
                    "wss://gateway.discord.gg/?v=9&encoding=json&compress=zstd-stream",
                    &[],
                    64 * 1024 * 1024,
                )
                .await?;
            let mut socket = GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
            let mut decoder = ZstdStream::new()?;
            let frame = socket.recv().await.ok_or("connection ended")??;
            let WsFrame::Binary(data) = frame else {
                return Err("expected binary frame".into());
            };
            let json: serde_json::Value = serde_json::from_slice(&decoder.decode(&data)?)?;
            println!("{}", serde_json::to_string_pretty(&json)?);
            socket.close(4000, "probe");
        }
    }
    Ok(())
}

struct ZstdStream {
    decoder: zstd::stream::raw::Decoder<'static>,
}
impl ZstdStream {
    fn new() -> std::io::Result<Self> {
        Ok(Self {
            decoder: zstd::stream::raw::Decoder::new()?,
        })
    }
    fn decode(&mut self, data: &[u8]) -> std::io::Result<Vec<u8>> {
        use zstd::stream::raw::{InBuffer, Operation, OutBuffer};
        let mut input = InBuffer::around(data);
        let mut result = Vec::new();
        while input.pos() < data.len() {
            let mut buf = [0u8; 65536];
            let mut output = OutBuffer::around(&mut buf);
            self.decoder.run(&mut input, &mut output)?;
            let n = output.pos();
            result.extend_from_slice(&buf[..n]);
        }
        Ok(result)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zstd::stream::raw::{Encoder, InBuffer, Operation, OutBuffer};
    #[test]
    fn streaming_frames() {
        let mut encoder = Encoder::new(0).unwrap();
        let mut decoder = ZstdStream::new().unwrap();
        for data in [b"first frame".as_slice(), b"second frame".as_slice()] {
            let mut compressed = Vec::new();
            let mut input = InBuffer::around(data);
            while input.pos() < data.len() {
                let mut buf = [0; 1024];
                let mut output = OutBuffer::around(&mut buf);
                encoder.run(&mut input, &mut output).unwrap();
                let n = output.pos();
                compressed.extend_from_slice(&buf[..n]);
            }
            loop {
                let mut buf = [0; 1024];
                let mut output = OutBuffer::around(&mut buf);
                let remaining = encoder.flush(&mut output).unwrap();
                let n = output.pos();
                compressed.extend_from_slice(&buf[..n]);
                if remaining == 0 {
                    break;
                }
            }
            assert_eq!(decoder.decode(&compressed).unwrap(), data);
        }
    }
}
