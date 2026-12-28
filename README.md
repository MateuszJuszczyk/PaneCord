<p align="center">
  <img src="docs/icon.png" width="112" alt="">
</p>

<h1 align="center">PaneCord</h1>

<p align="center">
  <strong>Discord as a real Mac app.</strong><br>
  Native, fast and 48 MB. Swift on the outside, Rust on the inside.
</p>

<p align="center">
  <a href="https://github.com/MateuszJuszczyk/PaneCord/releases"><strong>Download</strong></a> ·
  <a href="https://panecord.app">Website</a> ·
  <a href="https://github.com/MateuszJuszczyk/PaneCord/issues/new/choose">Report a problem</a> ·
  <a href="CONTRIBUTING.md">Contribute a fix</a>
</p>

![PaneCord in dark mode: servers and channels on the left, a conversation in the middle, members on the right](docs/screenshots/panecord.png)

<p align="center"><sub>Demo mode. The people and messages are made up.</sub></p>

> [!WARNING]
> **Discord does not allow third-party apps and may block your account.** PaneCord is unofficial and [identifies itself to Discord as the desktop app](docs/client-identity.md). Try it with a spare account first.

## Install

You need a Mac with Apple silicon or Intel, macOS 26 or later and [Homebrew](https://brew.sh).

```sh
brew install --cask mateuszjuszczyk/tap/panecord
```

You can also download the ZIP from [Releases](https://github.com/MateuszJuszczyk/PaneCord/releases) and move PaneCord to Applications.

**The first time you open it,** macOS will probably block it, because PaneCord is not notarized by Apple. Go to **System Settings → Privacy & Security**, find PaneCord and click **Open Anyway**. The app is signed with the project's own certificate.

Then sign in with a QR code from your phone, or with your email and password.

## What you can do

- **Chat.** Replies, reactions, threads, forums, polls, slash commands, GIFs, stickers, files and voice messages.
- **Talk.** Voice channels, direct calls and stages, with end-to-end encryption, camera, screen sharing with sound and a soundboard.
- **Get around fast.** Press <kbd>⌘</kbd><kbd>K</kbd> to jump anywhere. Search messages, see your mentions in one place and set your own shortcuts.
- **Run your server.** Roles, bans, AutoMod, audit log, invites, webhooks and events.
- **Use several accounts.** Switch between them without signing in again.
- **Make it yours.** Light and dark mode, Liquid Glass, themes, accent colours and message density. Available in 15 languages.

There are no ads, no paywall and no telemetry. Your login stays in the macOS Keychain.

## It's a beta

Expect rough edges. If something breaks, choose **Help → Report a Problem** in PaneCord and [open an issue](https://github.com/MateuszJuszczyk/PaneCord/issues/new/choose). Issues are public, so leave out messages, tokens and account details. Report security problems [privately](SECURITY.md).

The optional [FakeNitro plugin](docs/plugins.md) is off by default. Turning it on breaks Discord's terms and adds risk to your account.

## Update or uninstall

Choose **Check for Updates…** in PaneCord, or use Homebrew:

```sh
brew update && brew upgrade --cask --greedy panecord
```

To uninstall, first forget your accounts in PaneCord so their logins leave the Keychain. Then run:

```sh
brew uninstall --cask --zap panecord
```

`--zap` also moves settings, caches and local data to the Trash.

## Build it yourself

You need Swift 6.2+, Rust 1.88+ with the `aarch64-apple-darwin` and `x86_64-apple-darwin` targets (`rustup target add aarch64-apple-darwin x86_64-apple-darwin`), Python 3.9+, CMake and pkg-config.

```sh
git clone https://github.com/MateuszJuszczyk/PaneCord.git
cd PaneCord
./scripts/bundle-app.sh release build/release
open build/release/PaneCord.app
```

To look around without a Discord account, start it in demo mode:

```sh
PANECORD_MOCK=1 build/release/PaneCord.app/Contents/MacOS/PaneCord
```

The interface is SwiftUI and AppKit. The Discord protocol, voice and offline cache live in a Rust core. Start with the [architecture](docs/architecture.md) and [development](docs/development.md) guides, and read [CONTRIBUTING.md](CONTRIBUTING.md) before you open a pull request.

## License

PaneCord is free software under the [GNU GPL v3.0](LICENSE). It uses [Twemoji](https://github.com/jdecked/twemoji) artwork ([CC-BY 4.0](https://creativecommons.org/licenses/by/4.0/)) and other [voice](THIRD_PARTY_VOICE_NOTICES.txt), [network](THIRD_PARTY_TRANSPORT_NOTICES.txt) and [artwork](THIRD_PARTY_ARTWORK_NOTICES.txt) components.

Discord is a trademark of Discord Inc. PaneCord is not affiliated with or endorsed by Discord.
