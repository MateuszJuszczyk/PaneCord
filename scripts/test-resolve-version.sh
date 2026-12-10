#!/bin/bash
# Tests scripts/resolve-version.sh against throwaway git repositories.
set -euo pipefail
resolver="$(cd "$(dirname "$0")" && pwd)/resolve-version.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failures=0

expect() { # <description> <expected> <command...>
  local description="$1" expected="$2"; shift 2
  local actual
  actual="$("$@" 2>/dev/null)" || actual="<exit $?>"
  if [[ "$actual" == "$expected" ]]; then
    echo "ok   $description"
  else
    echo "FAIL $description: expected '$expected', got '$actual'"
    failures=$((failures + 1))
  fi
}

git_in() { git -C "$tmp/repo" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
mkdir "$tmp/repo"
git_in init -q
git_in commit -q --allow-empty -m one

expect "no tags falls back to 0.0.0" "0.0.0" "$resolver" "$tmp/repo"
git_in tag nightly
expect "a non-version tag is ignored" "0.0.0" "$resolver" "$tmp/repo"
git_in tag v0.1.0
expect "tag on HEAD, v stripped" "0.1.0" "$resolver" "$tmp/repo"
git_in commit -q --allow-empty -m two
expect "after a tag: latest tag, no -dev suffix" "0.1.0" "$resolver" "$tmp/repo"
git_in tag -a V0.2.0-beta.1 -m beta
expect "annotated pre-release tag, V stripped" "0.2.0-beta.1" "$resolver" "$tmp/repo"
git_in commit -q --allow-empty -m three
expect "commit after the pre-release tag" "0.2.0-beta.1" "$resolver" "$tmp/repo"

export PANECORD_VERSION=v1.2.3
expect "override wins, v stripped" "1.2.3" "$resolver" "$tmp/repo"
PANECORD_VERSION=0.3.0-rc.2 expect "override pre-release" "0.3.0-rc.2" "$resolver" "$tmp/repo"
for bad in "1" "1.2.3.4" "abc" "1.2.3-" "1.2.3 beta" "1.2.3+build" "v" "1.2.3-dev_x"; do
  PANECORD_VERSION="$bad" expect "rejects '$bad'" "<exit 2>" "$resolver" "$tmp/repo"
done
unset PANECORD_VERSION

git_in tag -d v0.1.0 V0.2.0-beta.1 >/dev/null
git_in tag junk-1
expect "no usable tags again" "0.0.0" "$resolver" "$tmp/repo"

[[ $failures -eq 0 ]] || { echo "$failures failure(s)"; exit 1; }
echo "all passed"
