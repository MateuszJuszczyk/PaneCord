use clap::{Parser, Subcommand};
use pc_transport::{Http, HttpRequest, NativeHttp, NativeWs, WsConnector, WsEvent, WsMessage};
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
                })
                .await?;
            println!(
                "{}\n{}",
                response.status,
                String::from_utf8_lossy(&response.body[..response.body.len().min(200)])
            );
        }
        Command::GatewayProbe => {
            let (sink, mut events) = NativeWs
                .connect("wss://gateway.discord.gg/?v=9&encoding=json", &[])
                .await?;
            while let Some(event) = events.recv().await {
                match event {
                    WsEvent::Message(WsMessage::Text(s)) => {
                        let json: serde_json::Value = serde_json::from_str(&s)?;
                        println!("{}", serde_json::to_string_pretty(&json)?);
                        sink.close(4000, "");
                        return Ok(());
                    }
                    WsEvent::Error(e) => return Err(e.into()),
                    WsEvent::Closed { .. } => return Err("connection closed before HELLO".into()),
                    _ => {}
                }
            }
            return Err("connection ended before HELLO".into());
        }
    }
    Ok(())
}
