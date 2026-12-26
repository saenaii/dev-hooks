#!/usr/bin/env bash
#
# Smoke tests for hooks/golang/lint.sh.
#
# Every test runs the hook inside a scratch git repository, exactly the way
# the pre-commit framework would call it: with the paths of the files that
# are staged for commit.

set -euo pipefail

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)/hooks/golang/lint.sh"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

failures=0

# --- helpers -----------------------------------------------------------------

setup_repo() {
  local repo="$1"

  mkdir -p "$repo"
  git -C "$repo" init -q
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name test
  (cd "$repo" && go mod init example.com/smoketest > /dev/null)
}

# run_hook <repo> <file>...: run the hook the way pre-commit would
run_hook() {
  local repo="$1"
  shift

  (cd "$repo" && "$HOOK" "$@")
}

# staged_blob <repo> <file>: print the staged version of a file
staged_blob() {
  local repo="$1"
  local file="$2"

  git -C "$repo" show ":$file"
}

# commit_all <repo> <message>: commit everything, so later edits change
# files that already exist in HEAD (churn detection only applies to those)
commit_all() {
  local repo="$1"

  git -C "$repo" add -A
  git -C "$repo" commit -qm "${2:-base}"
}

run_test() {
  local name="$1"
  shift

  if "$@"; then
    echo "PASS: $name"
  else
    echo "FAIL: $name" >&2
    failures=$((failures + 1))
  fi
}

# --- test cases --------------------------------------------------------------

test_ignores_non_go_files() {
  local repo="$WORK_DIR/not-go"

  setup_repo "$repo" || return 1
  echo "hello" > "$repo/README.md"

  run_hook "$repo" README.md || return 1

  if ! git -C "$repo" diff --cached --quiet; then
    echo "no file should have been staged" >&2
    return 1
  fi
}

test_rewrites_interface_to_any() {
  local repo="$WORK_DIR/rewrite"

  setup_repo "$repo" || return 1
  printf 'package main\n\nfunc Empty() interface{} { return nil }\n' > "$repo/main.go"
  git -C "$repo" add main.go || return 1

  run_hook "$repo" main.go || return 1

  grep -q "func Empty() interface{}" "$repo/main.go" || {
    echo "hook should leave the working tree untouched" >&2
    return 1
  }
  staged_blob "$repo" main.go | grep -q "func Empty() any" || {
    echo "rewrite should be staged" >&2
    return 1
  }
}

test_preserves_unstaged_edits_while_rewriting_index() {
  local repo="$WORK_DIR/unstaged-rewrite"

  setup_repo "$repo" || return 1
  printf 'package main\n\nfunc Empty() interface{} { return nil }\n' > "$repo/main.go"
  git -C "$repo" add main.go || return 1
  printf 'package main\n\nfunc Empty() interface{} { return nil }\n\n// unstaged note\n' > "$repo/main.go"

  run_hook "$repo" main.go || return 1

  staged_blob "$repo" main.go | grep -q "func Empty() any" || {
    echo "index should contain the rewrite" >&2
    return 1
  }
  grep -q "interface{}" "$repo/main.go" && grep -q "unstaged note" "$repo/main.go" || {
    echo "unstaged working tree edits should remain untouched" >&2
    return 1
  }
}

test_lints_staged_content_not_worktree_content() {
  local repo="$WORK_DIR/staged-lint"

  setup_repo "$repo" || return 1
  printf 'package main\n\nfunc Clean() string { return "ok" }\n' > "$repo/main.go"
  git -C "$repo" add main.go || return 1
  # This unstaged version violates funlen; the staged version remains clean.
  {
    echo 'package main'
    echo
    echo 'func Long() int {'
    for _ in $(seq 1 80); do echo "\t_ = 1"; done
    echo "\treturn 0"
    echo "}"
  } > "$repo/main.go"

  run_hook "$repo" main.go
}

test_only_touches_passed_files() {
  local repo="$WORK_DIR/scope"

  setup_repo "$repo" || return 1
  printf 'package main\n\nfunc A() interface{} { return nil }\n' > "$repo/a.go"
  printf 'package main\n\nfunc B() interface{} { return nil }\n' > "$repo/b.go"
  git -C "$repo" add a.go b.go || return 1

  run_hook "$repo" a.go || return 1

  staged_blob "$repo" a.go | grep -q "func A() any" || {
    echo "passed file should be rewritten in the index" >&2
    return 1
  }
  grep -q "interface{}" "$repo/b.go" || {
    echo "unpassed file should be untouched" >&2
    return 1
  }
  if staged_blob "$repo" b.go | grep -q "any"; then
    echo "unpassed file should not be staged" >&2
    return 1
  fi
}

test_passes_clean_go_files() {
  local repo="$WORK_DIR/clean"
  local staged_before
  local staged_after

  setup_repo "$repo" || return 1
  printf 'package main\n\nfunc Clean() string { return "ok" }\n' > "$repo/main.go"
  git -C "$repo" add main.go || return 1
  staged_before="$(staged_blob "$repo" main.go)"

  run_hook "$repo" main.go || return 1

  staged_after="$(staged_blob "$repo" main.go)"
  if [[ "$staged_before" != "$staged_after" ]]; then
    echo "a clean file should not be modified" >&2
    return 1
  fi
}

test_blocks_long_functions() {
  local repo="$WORK_DIR/too-long"

  setup_repo "$repo" || return 1
  {
    echo "package main"
    echo
    echo "func Long() int {"
    for _ in $(seq 1 80); do echo "	_ = 1"; done
    echo "	return 0"
    echo "}"
  } > "$repo/main.go"
  git -C "$repo" add main.go || return 1

  if run_hook "$repo" main.go; then
    echo "a function longer than 75 lines should be rejected" >&2
    return 1
  fi
}

test_blocks_high_complexity() {
  local repo="$WORK_DIR/complex"

  setup_repo "$repo" || return 1
  {
    echo "package main"
    echo
    echo "func Complex(n int) string {"
    echo '	s := ""'
    for i in $(seq 1 16); do echo "	if n > $i { s += \"x\" }"; done
    echo '	return s'
    echo "}"
  } > "$repo/main.go"
  git -C "$repo" add main.go || return 1

  if run_hook "$repo" main.go; then
    echo "a function above complexity 15 should be rejected" >&2
    return 1
  fi
}

# --- churn detection ---------------------------------------------------------

test_blocks_splitting_lines_of_existing_code() {
  local repo="$WORK_DIR/churn-split"

  setup_repo "$repo" || return 1
  printf 'package main\n\nimport "context"\n\nfunc Foo(ctx context.Context, s string) {\n\t_ = s\n}\n' > "$repo/main.go"
  commit_all "$repo" || return 1

  printf 'package main\n\nimport "context"\n\nfunc Foo(\n\tctx context.Context,\n\ts string,\n) {\n\t_ = s\n}\n' > "$repo/main.go"
  git -C "$repo" add main.go || return 1

  if run_hook "$repo" main.go; then
    echo "splitting lines of existing code should be rejected" >&2
    return 1
  fi

  if staged_blob "$repo" main.go | grep -q '^func Foo(ctx context.Context, s string) {$'; then
    echo "the hook must not silently reformat existing code" >&2
    return 1
  fi
}

test_blocks_joining_lines_of_existing_code() {
  local repo="$WORK_DIR/churn-join"

  setup_repo "$repo" || return 1
  printf 'package main\n\nimport "context"\n\nfunc Foo(\n\tctx context.Context,\n\ts string,\n) {\n\t_ = s\n}\n' > "$repo/main.go"
  commit_all "$repo" || return 1

  printf 'package main\n\nimport "context"\n\nfunc Foo(ctx context.Context, s string) {\n\t_ = s\n}\n' > "$repo/main.go"
  git -C "$repo" add main.go || return 1

  if run_hook "$repo" main.go; then
    echo "joining lines of existing code should be rejected" >&2
    return 1
  fi
}

test_blocks_blank_line_churn() {
  local repo="$WORK_DIR/churn-blank"

  setup_repo "$repo" || return 1
  printf 'package main\n\nfunc A() {\n\t_ = 1\n}\n\nfunc B() {\n\t_ = 2\n}\n' > "$repo/main.go"
  commit_all "$repo" || return 1

  # removing the blank line between the functions is formatting-only churn
  printf 'package main\n\nfunc A() {\n\t_ = 1\n}\nfunc B() {\n\t_ = 2\n}\n' > "$repo/main.go"
  git -C "$repo" add main.go || return 1

  if run_hook "$repo" main.go; then
    echo "blank-line changes in existing code should be rejected" >&2
    return 1
  fi
}

test_allows_real_change_with_minor_reformat() {
  local repo="$WORK_DIR/churn-minor"

  setup_repo "$repo" || return 1
  printf 'package main\n\nimport "context"\n\nfunc Foo(ctx context.Context, s string) {\n\t_ = s\n}\n' > "$repo/main.go"
  commit_all "$repo" || return 1

  # a new parameter plus a rewrap of the same signature: 4 churn lines,
  # below the threshold
  printf 'package main\n\nimport "context"\n\nfunc Foo(\n\tctx context.Context,\n\ts string,\n\tn int,\n) {\n\t_ = s\n\t_ = n\n}\n' > "$repo/main.go"
  git -C "$repo" add main.go || return 1

  run_hook "$repo" main.go || return 1
}

test_blocks_heavy_churn_mixed_into_real_change() {
  local repo="$WORK_DIR/churn-heavy"
  local base="package main"
  local churned="package main"

  setup_repo "$repo" || return 1
  base="$base"$'\n\nfunc Foo() {\n\t_ = 1\n}\n'
  for i in 1 2 3 4 5 6; do
    base="$base"$'func Bar'"$i"$'(a int, b string) {\n\t_ = a\n\t_ = b\n}\n\n'
  done
  printf '%s' "$base" > "$repo/main.go"
  commit_all "$repo" || return 1

  churned="$churned"$'\n\nfunc Renamed() {\n\t_ = 1\n}\n'
  for i in 1 2 3 4 5 6; do
    churned="$churned"$'func Bar'"$i"$'(\n\ta int,\n\tb string,\n) {\n\t_ = a\n\t_ = b\n}\n\n'
  done
  printf '%s' "$churned" > "$repo/main.go"
  git -C "$repo" add main.go || return 1

  if run_hook "$repo" main.go; then
    echo "heavy churn mixed into a real change should be rejected" >&2
    return 1
  fi
}

test_formats_new_files() {
  local repo="$WORK_DIR/new-file"

  setup_repo "$repo" || return 1
  printf 'package main\n\nfunc Base() {\n\t_ = 1\n}\n' > "$repo/a.go"
  commit_all "$repo" || return 1

  # a brand-new file may be written in any gofmt-legal style; the hook
  # canonicalizes it into the staged commit
  printf 'package main\n\nimport "context"\n\nfunc New(\n\tctx context.Context,\n\ts string,\n) {\n\t_ = s\n}\n' > "$repo/b.go"
  git -C "$repo" add b.go || return 1

  run_hook "$repo" b.go || return 1

  staged_blob "$repo" b.go | grep -q '^func New(ctx context.Context, s string) {$' || {
    echo "new file should be staged in canonical form" >&2
    return 1
  }
}

# --- runner ------------------------------------------------------------------

run_test "ignores non-Go files" test_ignores_non_go_files
run_test "rewrites interface{} to any in the index only" test_rewrites_interface_to_any
run_test "preserves unstaged edits while rewriting the index" test_preserves_unstaged_edits_while_rewriting_index
run_test "lints staged content instead of worktree content" test_lints_staged_content_not_worktree_content
run_test "leaves files outside the commit untouched" test_only_touches_passed_files
run_test "passes clean Go files unchanged" test_passes_clean_go_files
run_test "blocks functions longer than 75 lines" test_blocks_long_functions
run_test "blocks functions above cyclomatic complexity 15" test_blocks_high_complexity
run_test "blocks splitting lines of existing code" test_blocks_splitting_lines_of_existing_code
run_test "blocks joining lines of existing code" test_blocks_joining_lines_of_existing_code
run_test "blocks blank-line churn in existing code" test_blocks_blank_line_churn
run_test "allows a real change with minor reformatting" test_allows_real_change_with_minor_reformat
run_test "blocks heavy churn mixed into a real change" test_blocks_heavy_churn_mixed_into_real_change
run_test "formats new files with crlfmt" test_formats_new_files

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi

echo "all tests passed"
