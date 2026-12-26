#!/usr/bin/env bash

set -euo pipefail

if (($# != 2)); then
  echo "usage: next-tag.sh <latest-tag> <pull-request-title>" >&2
  exit 2
fi

latest="$1"
title="$2"
if [[ ! "$latest" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  echo "invalid latest semantic version tag: $latest" >&2
  exit 1
fi

major="${BASH_REMATCH[1]}"
minor="${BASH_REMATCH[2]}"
patch="${BASH_REMATCH[3]}"
title_prefix="${title%%:*}"

if [[ "$title_prefix" == *'!' ]]; then
  major=$((major + 1))
  minor=0
  patch=0
elif [[ "$title_prefix" == "feat" || "$title_prefix" == feat\(*\) ]]; then
  minor=$((minor + 1))
  patch=0
else
  patch=$((patch + 1))
fi

printf 'v%s.%s.%s\n' "$major" "$minor" "$patch"
