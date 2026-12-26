#!/usr/bin/env bash

set -euo pipefail

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../" && pwd)/hooks/git/protect-master.sh"
repo="$(mktemp -d)"
trap 'rm -rf "$repo"' EXIT

git -C "$repo" init -q -b master
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
printf 'base\n' >"$repo/file.txt"
git -C "$repo" add file.txt
git -C "$repo" commit -qm base

if (cd "$repo" && "$HOOK"); then
  echo "direct commits on master should be rejected" >&2
  exit 1
fi

git -C "$repo" switch -q -c feature
(cd "$repo" && "$HOOK")

git -C "$repo" switch -q master
git -C "$repo" rev-parse HEAD >"$repo/.git/MERGE_HEAD"
(cd "$repo" && "$HOOK")

echo "protect-master tests passed"
