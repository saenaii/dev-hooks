#!/usr/bin/env bash

set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../" && pwd)/scripts/release/next-tag.sh"

assert_tag() {
  local expected="$1"
  local latest="$2"
  local title="$3"
  local actual

  actual="$("$SCRIPT" "$latest" "$title")"
  if [[ "$actual" != "$expected" ]]; then
    echo "$title: expected $expected from $latest, got $actual" >&2
    exit 1
  fi
}

assert_tag v0.3.0 v0.2.9 'feat: add a hook'
assert_tag v1.0.0 v0.8.4 'feat!: change behavior'
assert_tag v1.0.0 v0.8.4 'fix(api)!: remove old API'
assert_tag v0.8.5 v0.8.4 'fix: handle edge case'
assert_tag v0.8.5 v0.8.4 'docs: clarify setup'

echo "release tag tests passed"
