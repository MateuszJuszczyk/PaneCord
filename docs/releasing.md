# Releasing PaneCord for Apple silicon

A local build and a public download have different acceptance criteria. These scripts never publish a release or submit software to Apple. Keep release archives out of the repository.

## Before signing

1. Use a fresh clone of the exact reviewed commit with the full Git history. Check `git status --porcelain --untracked-files=all` is empty. Run `./scripts/ci-local.sh` and record its result, duration and commit. Use a new build number higher than any previous distribution.
2. Review [the client identity](client-identity.md) and [Discord's platform policy](https://discord.com/safety/platform-manipulation-policy-explainer-oct-2023). The desktop identity and private login flows can put accounts at risk. Resolve platform authorization before a public rollout. A signing certificate cannot resolve that risk.
3. Review the licenses in Resources, including the supplemental notices for crates that omit their license files. Verify that the exact source archive, vendored changes, build instructions and third-party notices supplied with the binary meet the applicable redistribution requirements. Keep the corresponding source available to recipients.
4. Use a Developer ID Application certificate under the intended team and an existing notarytool Keychain profile. Keep credentials, session logs and private keys outside the checkout. See Apple's [distribution guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) and [code requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).

## Build and inspect

For a local rehearsal, omit the signing identity and team. An ad hoc build must fail both packaging modes. Set `PANECORD_VERSION` explicitly. The values below are examples.

```sh
export PANECORD_VERSION=0.2.0-rc.1 PANECORD_BUILD_NUMBER=200
export PANECORD_REGISTER_APP=0 PANECORD_UPDATES_ENABLED=false
# For distribution only, set PANECORD_CODESIGN_IDENTITY and PANECORD_TEAM_ID first.
./scripts/bundle-app.sh release build/rc
app=build/rc/PaneCord.app
./scripts/verify-bundle.sh "$app"
"$app/Contents/MacOS/PaneCord" --check-bundle >build/rc/first-launch.png
```

For a local ad hoc rehearsal, run `./scripts/test-release.sh "$app"` to check a relocated copy, both rejection paths and a modified resource. Inspect the PNG for a readable account warning and both actions. This command renders the initial screen without creating an account session. Inspect the reported revision, configuration, build number and modified flag. An export requires clean release metadata matching HEAD. Enable update checks only once the intended GitHub releases are publicly readable and the version ordering has been checked.

### Private app checks

`--check-bundle` also decodes a bundled Twemoji image and passes both `panecord://channels/1/2/3` and `discord://-/channels/1/2/3` through the linked Rust parser. These checks do not register a URL handler with macOS or contact a server.

To check existing microphone and camera permissions for this copy, run `"$app/Contents/MacOS/PaneCord" --check-bundle --require-media-access >/dev/null`. It exits unsuccessfully if either grant is unresolved or unavailable. It never prompts for access or starts recording. A successful result confirms the grants only. Test live capture and playback separately.

For a **local hardware test**, use `"$app/Contents/MacOS/PaneCord" --check-media-inputs` in an interactive terminal. Only enter `TEST` when you are ready for both devices to turn on briefly. Other answers cancel. macOS may ask for permission. The microphone uses the input chosen in Voice settings. The camera test selects a connected built-in or external camera. The two sources run sequentially, before any account session starts. The check discards samples and frames in memory and prints counts only. It never saves recordings, sends packets or captures the screen.

Success requires complete 20 ms audio frames, zero new frames during the measured mute interval, capture after reopening, at least five timestamped video frames and a stopped camera session. This checks local inputs. It does not measure speech quality, remote playback, or delivery through a live call.

For a device-free video check, run [`./scripts/test-video-roundtrip.sh`](../scripts/test-video-roundtrip.sh) after building the core. VideoToolbox encodes two striped frames. The Rust test normalizes the parameter sets, encrypts the frames with DAVE, packetizes them as RTP, reassembles them and verifies the decrypted bytes. The Swift viewer decodes the returned frames at both resolutions. The script removes its temporary files on exit. It uses cached dependencies and never requests camera or screen access.

## Notarize and export

Use a fresh destination for each command. The first ZIP is an input to Apple. Keep it private. Only a release operator with approval to submit this build should run the submission step.

```sh
./scripts/package-release.sh --prepare "$app" build/submission
xcrun notarytool submit build/submission/*-for-notarization.zip --keychain-profile "$NOTARY_PROFILE" --wait
```

Stop unless Apple returns **Accepted**. Inspect the submission log on failure. After acceptance, staple the ticket to the original app and create a new archive following [Apple's notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

```sh
xcrun stapler staple "$app"
./scripts/package-release.sh --export "$app" build/distribution
(cd build/distribution && shasum -a 256 -c SHA256SUMS)
```

The exporter verifies the team, Developer ID Application requirement, timestamp, hardened runtime, entitlements, resource files, embedded metadata, stapled ticket and Gatekeeper assessment. It repeats these checks on the unzipped copy. Export produces an arm64 ZIP, a source archive from the same commit and checksums. Retain the matching dSYM privately for symbolication.

## In-app updates

A build packaged with `PANECORD_UPDATES_ENABLED=true` and signed with Developer ID can replace itself. Every published release must attach the exported `PaneCord-<version>-macOS-arm64.zip` and `SHA256SUMS`, tagged `v<version>`. The app installs only an archive that matches the checksum, is signed by the same team and reports that newer version. Ad-hoc builds keep the browser download.

## Final acceptance on another Mac

- Download the final ZIP through a quarantining client on a clean macOS 26 machine. Confirm Gatekeeper accepts it offline. Compare About and the binary UUID with the recorded version and dSYM. Confirm the icon, Twemoji, translated warning and keyboard navigation. Quitting at the warning must leave sign-in idle.
- Use an isolated, authorized test environment. Check Keychain migration and denied access, launch after switching accounts, notification routing across windows, a deep link at cold start and forgotten-account behavior after restart. Never include a token or message text in the release evidence.
- Check microphone and camera permission denial, mute and push-to-talk across sleep, unplugging a camera, screen capture with audio, losing a share source and stopping a call. Confirm the receiving end stops hearing audio immediately on mute. Check proxy changes, interrupted connections and explicit recovery after a rate limit.
- Block release on any missing approval, failed check, privacy regression or unexplained account restriction. Keep the previous verified archive and matching source. On a regression stop distribution, record affected builds and verify data compatibility before recommending a downgrade.
