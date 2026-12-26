# dev-hooks

Shared git hooks for any repository, consumed through the
[pre-commit](https://pre-commit.com) framework.

## Requirements

In every repository that uses these hooks:

- [pre-commit](https://pre-commit.com)
- the Go toolchain (for `gofmt`)
- [golangci-lint](https://golangci-lint.run) v2
- [crlfmt](https://github.com/cockroachdb/crlfmt)
  (`go install github.com/cockroachdb/crlfmt@latest`; the hook finds it on
  PATH or in `go env GOPATH`/bin)

## Usage

Add this repository to `.pre-commit-config.yaml` — a complete example lives
in [.pre-commit-config.yaml.example](.pre-commit-config.yaml.example):

```yaml
repos:
  - repo: https://github.com/saenaii/dev-hooks
    rev: v0.2.1 # use a tag or commit
    hooks:
      - id: golang-lint
```

## Hooks

### golang-lint

Runs on the Go files staged for commit; other files are ignored.

1. **Rejects formatting churn.** For every staged file that already exists
   in HEAD, the HEAD and staged versions are formatted with `crlfmt` and
   compared (ignoring blank lines). If the canonical forms match, the
   commit only reformats existing code — lines split or joined, signatures
   rewrapped, blank lines moved — and is rejected. A real change that also
   buries more than 5 reformatting lines is rejected too. Existing code
   keeps its layout, so any gofmt-legal style already in the repository
   keeps working, including code written by others; new code is free to
   use any preferred style.
2. Rewrites `interface{}` to `any` with `gofmt -w -r` (which also applies
   standard formatting), then updates only the index so the change lands in
   the commit.
3. Formats brand-new files with `crlfmt` and updates only the index, so new code
   starts from one canonical layout.
4. Runs `golangci-lint` on the same files with the shared rules from
   [config/golang/golangci-lint.yml](config/golang/golangci-lint.yml):
   - function length at most 75 lines (`funlen`)
   - cyclomatic complexity at most 15 (`gocyclo`)
   - plus the golangci-lint standard linters

The hook checks a temporary checkout of the Git index, so lint sees the
exact staged content even when the working tree has additional edits. Safe
rewrites and formatting update only the index; unstaged working-tree edits
are left untouched. Lint issues in files outside the staged set never block
a commit.

Churn-detection notes:

- `crlfmt` runs with `-formatonly`, so imports are grouped but never
  added or removed; comment wording counts as a semantic change.
- Comments and string literals are otherwise preserved as written, so
  reflowing a long comment is not caught as churn.
- A blocked commit can be forced through with `git commit --no-verify`.

## Repository layout

    config/<language>/   shared linter configuration used by the hooks
    hooks/<language>/    hook entry points, one script per hook
    test/                smoke tests, mirroring the hooks/ layout

## Development

This repository also has a local pre-commit guard that rejects direct commits
to `master`. Install it in this checkout with `pre-commit install`; it is not
part of the hooks exposed to consuming repositories.

Run the smoke tests:

    bash test/hooks/golang/lint_test.sh

To add a hook for another language, add `hooks/<language>/<hook>.sh`,
register it in [.pre-commit-hooks.yaml](.pre-commit-hooks.yaml), and put its
shared configuration in `config/<language>/`.

## Releases

Closing a pull request as merged into `master` runs the release workflow. It
creates and pushes an annotated tag for the merge commit: `feat:` titles bump
the minor version, `!:` titles bump the major version, and other titles bump
the patch version. GitHub branch protection should also require pull requests
and block direct pushes to `master`; local hooks cannot enforce remote rules.
