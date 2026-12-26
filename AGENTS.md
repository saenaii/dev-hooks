# dev-hooks

Shared pre-commit hooks consumed by other repositories. User-facing docs
live in README.md.

## Release

Consumers pin `rev` in their `.pre-commit-config.yaml` to a **tag** of this
repository, so every user-facing change must end with a new tag — pushing
commits alone does not release anything.

Every change must reach `master` through a pull request. This repository's
local `.pre-commit-config.yaml` blocks ordinary commits on `master`; GitHub
branch protection must also require pull requests and block direct pushes.

When a pull request is merged into `master`, `.github/workflows/release-tag.yml`
creates and explicitly pushes an annotated tag for that merge commit. The
version bump follows the PR title: `feat:` -> minor, `!:` -> major, otherwise
patch. Use conventional PR titles so the automatic bump matches the change.

After the release tag is available, update the pinned tag in
`.pre-commit-config.yaml.example` through a pull request. Do not move or
re-create a published tag.
