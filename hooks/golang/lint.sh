#!/usr/bin/env bash
#
# Hook: golang-lint
#
# Lint the Go files that are staged for commit. All reads and rewrites happen
# in a temporary checkout of the index, so unstaged worktree edits are safe.
#
# For every staged Go file we:
#   1. reject formatting churn: a file that already exists in HEAD must
#      keep its layout (line wrapping, blank lines); reformatting it
#      belongs in a commit of its own
#   2. rewrite `interface{}` to `any` with gofmt and update only the index
#   3. format brand-new files with crlfmt and update only the index, so new code
#      starts from one canonical layout
#   4. run golangci-lint with the shared rules from config/golang/

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GOLANGCI_LINT_CONFIG="$REPO_ROOT/config/golang/golangci-lint.yml"
GOFMT_REWRITE_RULE='interface{} -> any'

# Churn detection formats the HEAD and staged versions of a file with
# crlfmt and compares the results: crlfmt folds line wrapping into one
# canonical layout, so pure reformatting cancels out while real edits
# survive. Blank lines are ignored in the comparison because gofmt leaves
# their placement to the author. The settings below are the baseline for
# that comparison and the layout applied to new files.
CRLFMT_WRAP=100   # crlfmt's default wrap column
CHURN_MAX_LINES=5 # churn lines tolerated when a commit also has real edits

# Resolved by require_crlfmt: crlfmt on PATH, or the copy the go
# toolchain's `go install` puts in GOPATH/bin, which is often not on PATH.
CRLFMT_BIN=""

CHURN_DIR="$(mktemp -d)"
INDEX_DIR="$CHURN_DIR/index"
trap 'rm -rf "$CHURN_DIR"' EXIT

main() {
  local go_files=()
  local path

  for path in "$@"; do
    if [[ "$path" == *.go ]]; then
      go_files+=("$path")
    fi
  done

  if ((${#go_files[@]} == 0)); then
    exit 0
  fi

  mkdir -p "$INDEX_DIR"
  git checkout-index --all --prefix="$INDEX_DIR/"
  local indexed_files=()
  for path in "${go_files[@]}"; do
    if [[ -f "$INDEX_DIR/$path" ]]; then
      indexed_files+=("$path")
    fi
  done

  require_crlfmt
  detect_format_churn "${go_files[@]}"
  rewrite_interface_to_any "${go_files[@]}"
  canonicalize_new_files "${go_files[@]}"
  run_golangci_lint "${indexed_files[@]}"
}

require_crlfmt() {
  CRLFMT_BIN="$(command -v crlfmt || true)"

  if [[ -z "$CRLFMT_BIN" ]]; then
    local candidate
    candidate="$(go env GOPATH 2>/dev/null || true)/bin/crlfmt"
    if [[ -x "$candidate" ]]; then
      CRLFMT_BIN="$candidate"
    fi
  fi

  if [[ -z "$CRLFMT_BIN" ]]; then
    echo "golang-lint: crlfmt not found; install it with" >&2
    echo "  go install github.com/cockroachdb/crlfmt@latest" >&2
    return 1
  fi
}

# Rewrite `interface{}` to `any` in the index snapshot and write the result
# back to the index without touching the worktree.
rewrite_interface_to_any() {
  local formatted_files
  local file

  local indexed_files=()
  local original
  for original in "$@"; do indexed_files+=("$INDEX_DIR/$original"); done
  formatted_files="$(gofmt -l -r "$GOFMT_REWRITE_RULE" "${indexed_files[@]}")"

  if [[ -z "$formatted_files" ]]; then
    return 0
  fi

  while IFS= read -r file; do
    gofmt -w -r "$GOFMT_REWRITE_RULE" "$file"
    update_index_file "${file#"$INDEX_DIR"/}" "$file"
    echo "golang-lint: gofmt fixed and updated the index for ${file#"$INDEX_DIR"/}"
  done <<< "$formatted_files"
}

# canonical_form <src> <dst>: copy <src> to <dst> and rewrite the copy into
# crlfmt's canonical form. -formatonly keeps this pure formatting —
# imports are grouped but never resolved — so the result does not depend
# on the surrounding module and can run on copies in a scratch directory.
canonical_form() {
  local src="$1"
  local dst="$2"

  cp "$src" "$dst"
  if ! "$CRLFMT_BIN" -formatonly -wrap "$CRLFMT_WRAP" -w "$dst" >/dev/null 2>&1; then
    echo "golang-lint: crlfmt cannot parse $src" >&2
    return 1
  fi
}

# diff_lines <a> <b>: print how many lines differ between two files.
diff_lines() {
  diff "$1" "$2" | grep -c '^[<>]' || true
}

# strip_blank_lines: drop blank lines from stdin.
strip_blank_lines() {
  grep -v '^[[:space:]]*$'
}

# detect_format_churn <file>...: fail when a staged file only reformats
# existing code, or buries more than CHURN_MAX_LINES reformatting lines in
# a real change. Files that are new in this commit are skipped: new code
# may be written in any gofmt-legal style.
detect_format_churn() {
  local file
  local base="$CHURN_DIR/base.go"
  local staged="$CHURN_DIR/staged.go"
  local base_canon="$CHURN_DIR/base.canonical.go"
  local staged_canon="$CHURN_DIR/staged.canonical.go"
  local text_lines
  local semantic_lines
  local churn_lines
  local failed=0

  for file in "$@"; do
    if ! git show "HEAD:$file" >"$base" 2>/dev/null; then
      continue # new file: its style is free
    fi
    cp "$INDEX_DIR/$file" "$staged"

    if cmp -s "$base" "$staged"; then
      continue
    fi

    canonical_form "$base" "$base_canon" || return 1
    canonical_form "$staged" "$staged_canon" || return 1

    text_lines="$(diff_lines "$base" "$staged")"

    if diff <(strip_blank_lines <"$base_canon") <(strip_blank_lines <"$staged_canon") >/dev/null; then
      echo "golang-lint: $file only reformats existing code ($text_lines churn lines)" >&2
      echo "  unstage it with: git restore --staged $file" >&2
      echo "  or commit the reformatting on its own" >&2
      failed=1
      continue
    fi

    semantic_lines="$(diff_lines <(strip_blank_lines <"$base_canon") <(strip_blank_lines <"$staged_canon"))"
    churn_lines=$((text_lines - semantic_lines))
    if ((churn_lines < 0)); then
      churn_lines=0
    fi

    if ((churn_lines > CHURN_MAX_LINES)); then
      echo "golang-lint: $file mixes $churn_lines formatting-only lines into a real change" >&2
      echo "  ($text_lines diff lines, $semantic_lines semantic)" >&2
      echo "  reformatting existing code belongs in a commit of its own" >&2
      failed=1
    fi
  done

  return "$failed"
}

# canonicalize_new_files <file>...: format files that do not exist in HEAD
# with crlfmt and update the index, so new code starts from the canonical
# layout. Files already in that layout are left untouched. Existing files
# are never rewritten: their layout is protected by detect_format_churn.
canonicalize_new_files() {
  local file
  local pending

  for file in "$@"; do
    if git show "HEAD:$file" >/dev/null 2>&1; then
      continue
    fi

    local indexed="$INDEX_DIR/$file"
    pending="$("$CRLFMT_BIN" -formatonly -wrap "$CRLFMT_WRAP" -diff "$indexed" 2>/dev/null || true)"
    if [[ -n "$pending" ]]; then
      "$CRLFMT_BIN" -formatonly -wrap "$CRLFMT_WRAP" -w "$indexed" >/dev/null
      update_index_file "$file" "$indexed"
      echo "golang-lint: crlfmt formatted and updated the index for $file"
    fi
  done
}

# The shared config lives outside the checked repository, and golangci-lint
# would print issue paths relative to it (a chain of "../"). Absolute paths
# keep the output readable in every consumer repository.
run_golangci_lint() {
  (cd "$INDEX_DIR" && golangci-lint run --config "$GOLANGCI_LINT_CONFIG" --path-mode abs "$@")
}

# update_index_file <repo-path> <snapshot-path>: replace one index entry
# while preserving its mode and leaving the working tree untouched.
update_index_file() {
  local repo_path="$1"
  local snapshot_path="$2"
  local mode
  local blob

  mode="$(git ls-files --stage -- "$repo_path" | awk 'NR == 1 { print $1 }')"
  blob="$(git hash-object -w "$snapshot_path")"
  git update-index --cacheinfo "$mode,$blob,$repo_path"
}

main "$@"
