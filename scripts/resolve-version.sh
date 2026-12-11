#!/bin/bash
# Prints the app version for scripts/bundle-app.sh on stdout.
#   1. $PANECORD_VERSION when set (a leading v/V is stripped; must be dotted, e.g. 0.2.0 or 0.2.0-beta.1).
#   2. Otherwise the git tag on HEAD, or the latest tag reachable from HEAD.
#   3. 0.0.0 when the repository has no tags.
# The version carries no "-dev" or commit suffix: UpdateChecker sorts a pre-release before the
# same numbers without one, so a build after v0.1.0 labelled 0.1.0-dev would be offered v0.1.0.
# Usage: scripts/resolve-version.sh [repo-dir]   (default: the repository containing this script)
set -euo pipefail
repo="${1:-$(cd "$(dirname "$0")/.." && pwd)}"

normalize() {
  local value="${1#"${1%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  value="${value#[vV]}"
  if [[ "$value" =~ ^[0-9]+(\.[0-9]+){1,2}(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$ ]]; then
    printf '%s\n' "$value"
  else
    return 1
  fi
}

if [[ -n "${PANECORD_VERSION:-}" ]]; then
  normalize "$PANECORD_VERSION" || {
    echo "PANECORD_VERSION '$PANECORD_VERSION' is not a version like 0.2.0 or 0.2.0-beta.1" >&2
    exit 2
  }
  exit 0
fi

tag=""
for args in "--exact-match" "--abbrev=0"; do
  # shellcheck disable=SC2086
  if tag="$(git -C "$repo" describe --tags $args --match 'v[0-9]*' --match 'V[0-9]*' --match '[0-9]*' HEAD 2>/dev/null)"; then
    break
  fi
  tag=""
done

if [[ -z "$tag" ]]; then
  echo "warning: no version tag found; using 0.0.0 (set PANECORD_VERSION to override)" >&2
  echo "0.0.0"
  exit 0
fi
normalize "$tag" || {
  echo "Git tag '$tag' is not a version like v0.2.0; set PANECORD_VERSION to override" >&2
  exit 2
}
