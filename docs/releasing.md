# Releasing PaneCord for Apple silicon

A local build and a public download have different acceptance criteria. Only the separate publication command writes to GitHub. Keep release archives out of the repository.

## Before signing

1. Use a fresh clone of the exact reviewed commit with the full Git history. Check `git status --porcelain --untracked-files=all` is empty. Run `./scripts/ci-local.sh` and record its result, duration and commit. Use a new build number higher than any previous distribution.
2. Review [the client identity](client-identity.md) and [Discord's platform policy](https://discord.com/safety/platform-manipulation-policy-explainer-oct-2023). The desktop identity and private login flows can put accounts at risk. Resolve platform authorization before a public rollout. A signing certificate cannot resolve that risk.
3. Review the licenses in Resources, including the supplemental notices for crates that omit their license files. Verify that the exact source archive, vendored changes, build instructions and third-party notices supplied with the binary meet the applicable redistribution requirements. Keep the corresponding source available to recipients.

## Owner setup, once

Run `scripts/signing/create.sh` privately on the owner's Mac. Choose distinct strong passwords for the encrypted backup and signing keychain. Store the passwords separately from an offline copy of `~/Library/PaneCordSigning/backup.p12`. Record the printed certificate fingerprint independently. Keep the entire directory outside Git and CI. The script refuses to overwrite an existing directory, restores the keychain search list and adds no system trust. If setup is interrupted, inspect the directory before retrying.

Keep the same identity across versions. To recover, import the backup into a dedicated keychain named `release.keychain-db` in that directory using Keychain Access. Export the public certificate as `certificate.pem` and compare its SHA-256 fingerprint with the original before signing. Losing the key can force everyone to approve and sign in again.

## Rehearse and package

Run `scripts/test-release.sh` from a clean checkout on macOS. It uses a disposable keychain, builds twice, compares the identifier and certificate requirement, and checks rejection and offline launch. Signing may prompt for Keychain access. Do not select the owner's keychain during rehearsal.

Unlock the owner's signing keychain in Keychain Access. It locks again after an hour or when the Mac sleeps, so unlock it right before the build. Run `scripts/release.sh 0.2.0-beta.1`. Inspect the arm64 ZIP, source tarball and SHA256SUMS in `build/releases/0.2.0-beta.1/`. The command enables update checks and verifies the unpacked signature and metadata against the local certificate and HEAD. It refuses to overwrite an existing output. Keep local builds ad hoc with `scripts/bundle-app.sh release`.

Compare extracted contents across rehearsals. ZIP timestamps, signing time, signature data, SwiftPM's temporary resource fallback path and the linked executable UUID can vary. Investigate other differences before publishing. The source archive comes from the same commit.

## Publish only with owner approval

After acceptance, ensure the reviewed commit is on GitHub and the version tag is unused. Run `scripts/publish-release.sh 0.2.0-beta.1` from that commit and type the exact version without v. The command checks the staged files again, then creates the GitHub release with all three assets. A version with a suffix is marked as a prerelease.

## Final acceptance on another Mac

- Download the final ZIP through a quarantining client on a clean macOS 26 machine. This self-signed build has no Apple notarization. After the first blocked launch use System Settings → Privacy & Security → Open Anyway. Keep quarantine intact. Verify the next signed version retains approval and login. Expect a one-time sign-in after the ad hoc 0.1.0 release. Compare About and the binary UUID with the recorded version and dSYM. Confirm the icon, Twemoji, translated warning and keyboard navigation. Quitting at the warning must leave sign-in idle.
- Use an isolated, authorized test environment. Check Keychain migration and denied access, launch after switching accounts, notification routing across windows, a deep link at cold start and forgotten-account behavior after restart. Never include a token or message text in the release evidence.
- Check microphone and camera permission denial, mute and push-to-talk across sleep, unplugging a camera, screen capture with audio, losing a share source and stopping a call. Confirm the receiving end stops hearing audio immediately on mute. Check proxy changes, interrupted connections and explicit recovery after a rate limit.
- Block release on any missing approval, failed check, privacy regression or unexplained account restriction. Keep the previous verified archive and matching source. On a regression stop distribution, record affected builds and verify data compatibility before recommending a downgrade.

## Login and privacy checks after an update

Run `scripts/test-keychain-upgrade.sh` from a clean commit on macOS. It builds two versions in a temporary clone with a test-only entry point. The first saves synthetic session and account values in a disposable keychain that behaves like the login keychain. macOS ties them to the code hash of that build, because a self-signed certificate has no Apple team. The second must find both, be refused without a dialog, and read them after saving them itself. The dialog in between needs a person, so it belongs to the checks below. The script restores the keychain search list and default on exit.

Check these separately by hand in a disposable macOS user with test accounts.

- Update between releases signed with the same certificate. Expect the login screen to offer the saved login. Allow it in the macOS dialog, relaunch and expect no further question. Switching to another saved account asks once for that account. Refuse once as well and confirm that the login is still offered. Lock the keychain, retry after unlocking and confirm that all accounts remain.
- Upgrade from ad hoc 0.1.0. Expect one explanation on the login screen. Sign in again for each saved account and relaunch. The old secrets stay in the keychain under their original names. Removing a new login does not revoke those old sessions. Revoke them in Discord’s session settings if needed.
- Grant microphone, camera and screen recording access before each upgrade. Test a call, camera preview and screen sharing afterwards. macOS normally recognizes a stable signing requirement, but a change from ad hoc signing may require fresh consent. Check System Settings → Privacy & Security for each permission and restart PaneCord if macOS asks. Screen sharing can still require choosing a window or display each time. The keychain check cannot verify consent dialogs or actual capture.
