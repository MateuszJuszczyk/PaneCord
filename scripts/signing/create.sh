#!/bin/bash
set -euo pipefail
umask 077
dir="$HOME/Library/PaneCordSigning"
args=()
unlock=()
backup_password=""
case "${1:-}" in
  '') ;;
  --disposable)
    dir="${2:?Provide a new temporary directory}"
    chain_password="$(openssl rand -hex 32)"
    args=(-p "$chain_password")
    unlock=(-k "$chain_password")
    backup_password="$(openssl rand -hex 32)" ;;
  *) exit 2 ;;
esac
mkdir "$dir"
cd "$dir"
keychain="$PWD/release.keychain-db"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/config" <<CONFIG
[req]
distinguished_name = dn
prompt = no
x509_extensions = signing
[dn]
CN = PaneCord $(openssl rand -hex 8)
[signing]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONFIG
openssl req -new -x509 -sha256 -days 7300 -newkey rsa:3072 -nodes \
  -config "$tmp/config" -keyout "$tmp/key" -out certificate.pem
if [[ -z "$backup_password" ]]; then
  read -rs -p "Backup password: " backup_password
  echo
  read -rs -p "Repeat backup password: " repeat
  echo
  [[ -n "$backup_password" && "$backup_password" == "$repeat" ]] || exit 1
  unset repeat
fi
# Keychain Access cannot reliably import files from newer OpenSSL versions.
/usr/bin/openssl pkcs12 -export -in certificate.pem -inkey "$tmp/key" -out backup.p12 \
  -passout stdin <<< "$backup_password"
unset backup_password
# Use a separate, ephemeral import password so the backup password never
# appears in the process list.
password="$(openssl rand -hex 32)"
/usr/bin/openssl pkcs12 -export -in certificate.pem -inkey "$tmp/key" \
  -out "$tmp/import.p12" -passout stdin <<< "$password"
rm "$tmp/key"
# create-keychain adds to the search list. Restore its original order immediately,
# also when interrupted.
security list-keychains -d user > "$tmp/list"
previous=()
while IFS= read -r line; do
  path="${line#*\"}"
  previous+=("${path%\"*}")
done < "$tmp/list"
trap 'rm -rf "$tmp"; security list-keychains -d user -s ${previous[@]+"${previous[@]}"}' EXIT
trap 'exit 1' HUP INT TERM
echo "Choose a password for the dedicated signing keychain."
security create-keychain "${args[@]+"${args[@]}"}" "$keychain"
security list-keychains -d user -s "${previous[@]}"
security import "$tmp/import.p12" -k "$keychain" -f pkcs12 -P "$password" -T /usr/bin/codesign
# Let codesign use the key without a dialog. Asks for the keychain password once more.
security set-key-partition-list -S apple-tool:,apple: -s "${unlock[@]+"${unlock[@]}"}" "$keychain" >/dev/null
# The default five minute lock is shorter than a clean release build.
security set-keychain-settings -l -u -t 3600 "$keychain"
openssl x509 -in certificate.pem -noout -fingerprint -sha256
