#!/bin/bash
# Run from a committed checkout. Only the disposable bundles contain the probe.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ -z "$(git status --porcelain --untracked-files=all)" ]] || exit 1
work="$(mktemp -d /private/tmp/panecord-upgrade.XXXXXXXX)"
export PANECORD_SIGNING_DIR="$work/signing" PANECORD_REGISTER_APP=0
chain="$PANECORD_SIGNING_DIR/release.keychain-db"
# macOS ties an item to the build that wrote it only in keychains of a folder with this name,
# as the login keychain is. Anywhere else every build of one certificate may read it.
logins="$work/Library/Keychains/logins.keychain-db"
trap 'rm -rf "$work"' EXIT
security list-keychains -d user > "$work/list"
security default-keychain -d user > "$work/default"
previous=()
while IFS= read -r line; do
  path="${line#*\"}"
  previous+=("${path%\"*}")
done < "$work/list"
original="$(sed -E 's/^[[:space:]]*"//;s/"$//' "$work/default")"
[[ -n "$original" && ${#previous[@]} -gt 0 ]]
cleanup() {
  result=$?
  trap - EXIT
  set +e
  for file in "$chain" "$logins"; do
    if [[ -f "$file" ]]; then
      security delete-keychain "$file" || result=1
    fi
  done
  if ! security list-keychains -d user | cmp -s - "$work/list"; then
    security list-keychains -d user -s "${previous[@]}" || result=1
  fi
  if ! security default-keychain -d user | cmp -s - "$work/default"; then
    security default-keychain -d user -s "$original" || result=1
  fi
  rm -rf "$work"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
git clone --quiet --no-local . "$work/source"
cd "$work/source"
# Enter before SwiftUI, session restoration, defaults or network startup.
python3 - <<'PY'
from pathlib import Path
p = Path("app/Sources/PaneCord/PaneCordApp.swift")
source = p.read_text()
entry = "@MainActor static func main() {"
assert source.count(entry) == 1
p.write_text(source.replace(entry, entry + """
        do { try runUpgradeProbe(); exit(EXIT_SUCCESS) }
        catch { exit(EXIT_FAILURE) }
"""))
PY
cat >> app/Sources/PaneCordKit/Services/SessionKeychain.swift <<'SWIFT'

private struct ProbeBackend: SessionKeychainBackend, @unchecked Sendable {
    let chain: SecKeychain
    let nonce: String
    let system = SystemKeychainBackend()

    func scoped(_ query: [String: Any], adding: Bool) -> [String: Any] {
        var request = query
        let key = kSecAttrService as String
        request[key] = nonce + "." + (query[key] as! String)
        if adding { request[kSecUseKeychain as String] = chain }
        else { request[kSecMatchSearchList as String] = [chain] }
        return request
    }
    func copy(_ query: [String: Any]) -> (OSStatus, Any?) { system.copy(scoped(query, adding: false)) }
    func add(_ attributes: [String: Any]) -> OSStatus { system.add(scoped(attributes, adding: true)) }
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        system.update(scoped(query, adding: false), values: values)
    }
    func delete(_ query: [String: Any]) -> OSStatus { errSecParam }
}

public func runUpgradeProbe() throws {
    let args = CommandLine.arguments
    var chain: SecKeychain?
    guard args.count == 4, SecKeychainSetUserInteractionAllowed(false) == errSecSuccess,
          SecKeychainOpen(args[1], &chain) == errSecSuccess, let chain,
          CredentialSlot.suffix != ".local" else { throw KeychainFailure(status: errSecParam) }
    let backend = ProbeBackend(chain: chain, nonce: args[2])
    let session = SessionKeychain(backend: backend, suffix: CredentialSlot.suffix)
    let accounts = KeychainAccountTokenStore(backend: backend, suffix: CredentialSlot.suffix)
    switch args[3] {
    case "write":
        try session.save("session-" + args[2])
        try accounts.save("account-" + args[2], for: 42)
    case "refused":
        // The item is there, and the app can tell that only the person may open it.
        for read in [{ try session.load() }, { try accounts.token(for: 42) }] {
            do { _ = try read(); throw KeychainFailure(status: errSecSuccess) }
            catch let failure as KeychainFailure where failure.needsPermission {}
        }
    default:
        guard try session.load() == "session-" + args[2],
              try accounts.token(for: 42) == "account-" + args[2] else {
            throw KeychainFailure(status: errSecDecode)
        }
    }
    print("PASS " + args[3])
}
SWIFT
scripts/signing/create.sh --disposable "$PANECORD_SIGNING_DIR"
nonce="$(openssl rand -hex 24)"
for n in 1 2; do
  PANECORD_VERSION="0.2.$n" scripts/bundle-app.sh release "$work/$n"
  app="$work/$n/PaneCord.app"
  codesign -d -r- "$app" 2>&1 | grep '^designated =>' > "$work/$n/dr"
done
cmp "$work/1/dr" "$work/2/dr"
# Created last: a new keychain locks itself after five minutes.
mkdir -p "$(dirname "$logins")"
password="$(openssl rand -hex 32)"
security create-keychain -p "$password" "$logins"
security list-keychains -d user -s "${previous[@]}"
security unlock-keychain -p "$password" "$logins"
probe() { "$work/$1/PaneCord.app/Contents/MacOS/PaneCord" "$logins" "$nonce" "$2" | grep -Fx "PASS $2"; }
probe 1 write
probe 1 read
# The update finds the login of the first version and may not read it without the person.
probe 2 refused
# Saving, which the app also does right after they allowed it, makes the login its own.
probe 2 write
probe 2 read
probe 1 refused
