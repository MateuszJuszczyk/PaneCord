//! Developer command-line interface for PaneCord.
fn main() {
    match std::env::args().nth(1).as_deref() {
        Some("version") => println!("{}", env!("CARGO_PKG_VERSION")),
        Some("gateway-probe") => eprintln!("gateway probe is not implemented"),
        _ => eprintln!("Usage: pc-cli <version|gateway-probe>"),
    }
}
