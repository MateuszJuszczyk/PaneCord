# Sourced by release scripts. Apple code requirements use a SHA-1 leaf hash.
dir="${PANECORD_SIGNING_DIR:-$HOME/Library/PaneCordSigning}"
keychain="$dir/release.keychain-db"
leaf="$(openssl x509 -in "$dir/certificate.pem" -outform DER | shasum -a 1 | awk '{print $1}')"
[[ "$leaf" =~ ^[0-9a-f]{40}$ ]]
requirement="identifier \"app.panecord.PaneCord\" and certificate leaf = H\"$leaf\""
