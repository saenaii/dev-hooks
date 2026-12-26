#!/usr/bin/env bash
# Reject ordinary commits made directly on master. Merge commits are allowed
# so users can complete an approved pull request locally.

set -euo pipefail

branch="$(git symbolic-ref --quiet --short HEAD || true)"
if [[ "$branch" != "master" ]]; then
  exit 0
fi

if git rev-parse --quiet --verify MERGE_HEAD >/dev/null; then
  exit 0
fi

echo "protect-master: direct commits to master are not allowed; create a branch and open a pull request" >&2
exit 1
