# PaneCord app

Run `../scripts/swiftw build` and `../scripts/swiftw test` from this directory. Run `../scripts/bundle-app.sh debug` to create `build/PaneCord.app` at the repository root, then open it with Finder or `open ../build/PaneCord.app`.

`Sources/PaneCord` contains the application entry point. `Sources/PaneCordKit` contains the mock service, state, and views; `Tests` contains unit tests. A future Rust adapter can implement `DiscordClientService` and be injected into `AppState`.

The UI currently uses mock data and is not connected to Discord. See [implementation status](../docs/status.md). The separate `PaneCordCore` package includes native URLSession transports and the UniFFI bridge.
