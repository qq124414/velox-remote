use std::net::SocketAddr;

use anyhow::Result;
use tracing_subscriber::EnvFilter;
use vx_relay::{RelayConfig, RelayServer};

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .init();

    let mut cfg = RelayConfig::default();
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--control" | "-c" => {
                if let Some(val) = args.next() {
                    cfg.control_addr = val.parse::<SocketAddr>()?;
                }
            }
            "--udp" | "-u" => {
                if let Some(val) = args.next() {
                    cfg.udp_addr = val.parse::<SocketAddr>()?;
                }
            }
            "--help" | "-h" => {
                println!(
                    "Velox Remote Signaling, STUN & UDP Relay Server\n\n\
                     USAGE:\n  vx-relay [--control [::]:47990] [--udp [::]:47991]\n"
                );
                return Ok(());
            }
            other => {
                eprintln!("unknown argument: {other}");
                std::process::exit(2);
            }
        }
    }

    let server = RelayServer::start(cfg).await?;
    tracing::info!(
        control = %server.control_addr(),
        udp_stun_relay = %server.udp_addr(),
        "vx-relay server listening"
    );

    tokio::signal::ctrl_c().await?;
    tracing::info!("shutting down vx-relay");
    server.shutdown();
    Ok(())
}
