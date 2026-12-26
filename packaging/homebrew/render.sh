#!/bin/bash
# Render from the distribution ZIP. Repacking the same app may change its digest.
set -euo pipefail
version="${1:?Expected version}"
zip="${2:?Expected ZIP}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$ ]]
digest="$(shasum -a 256 < "$zip")"
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/${digest%% *}/g" "$(dirname "$0")/panecord.rb.in"
