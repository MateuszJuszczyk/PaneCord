# Release checklist

Evidence for 0.2.0-beta.1. Every row needs a result, date and commit before publication. A missing row blocks the release. No checklist can rule out Discord blocking an account.

`Offline` means automated tests without a Discord account. `Open` means nobody has shown it working yet.

## Evidence

| Flow | Evidence | Status | Date | Commit |
|---|---|---|---|---|
| Whole test suite | `scripts/ci-local.sh` | Recorded in the pull request | | |
| Connection drops, resume, network change | Gateway and session tests in `scripts/ci-local.sh` | Offline | | |
| Interrupted write, damaged or older database | `pc-cache` tests in `scripts/ci-local.sh` | Offline | | |
| Calls: join, leave, sleep, revoked permission, DAVE | `pc-voice`, `VoiceControllerTests`, `VideoSendTests` | Offline | | |
| Login, saved accounts, switching A, B, A | `pc-auth`, `SessionTests`, `AccountSwitchTests` | Offline | | |
| Chat, search, notifications, message order | `pc-http`, `pc-ffi`, `PaneCordKitTests` | Offline | | |
| Signing with one identity, rejection of others | `scripts/test-release.sh` | Open | | |
| Login survives an update | `scripts/test-keychain-upgrade.sh` | Open | | |
| In-app update from version 1 to 2 | Two signed builds | Open | | |
| Homebrew install, upgrade, zap, kept approval | `packaging/homebrew/test.sh` | Open | | |
| Cask rules | `brew style` and `brew audit` on the generated cask | Open | | |
| Clean macOS 26 on Apple silicon and Intel: install, block, Open Anyway, demo, login screen, both updates, removal | Virtual machine or hardware of each architecture, a screenshot of each step | Open | | |
| Microphone, camera, video encode/decode, screen share with audio and DAVE on Intel | Intel Mac test call, local diagnostics | Open | | |
| Microphone, camera and screen permission after an update | Virtual machine or the owner | Open | | |
| Nothing private becomes public | `python3 scripts/public-audit/audit.py` exits 0 | Open, clean-up needed | | |

The rows marked Open need two signed release builds, an interactive macOS session, or both.

## Only the owner can check

- Real sign-in and a call between two test accounts: QR, password, second factor, captcha, sound both ways, camera, screen sharing.
- The microphone and camera indicators go out after leaving, being disconnected, sleeping and quitting.
- Sleep and wake during a call, also with Bluetooth headphones. Unplugging devices. Losing the network.
- Notifications: permission, sound and replying from the notification.
- A large attachment followed at once by text, compared with the official client.
- Upgrade from 0.1.0: one explanation, then signing in again. A locked keychain.
- An offline copy of the signing key exists and its password is stored separately.
- Approve the list of issues, comments, edit history and release files to clean up.

## Publish

Only after every row is filled in and the owner agrees, from the reviewed commit:

```sh
scripts/publish-release.sh 0.2.0-beta.1
```

The command asks for the version again before it writes to GitHub. The Homebrew tap is updated separately with the generated `panecord.rb`.
