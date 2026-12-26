# Contributing to jgoose

Thanks for helping. Bug reports, fixes, tests and docs are all welcome.

## Setup

1. Install the Goose compiler (a release from https://github.com/aardappel/goose/releases, or `scripts/install-goose.sh`), a C compiler and libcurl headers (`libcurl4-openssl-dev` on Debian/Ubuntu; macOS has them).
2. Build and run:

```sh
goose build jgoose.goose
./jgoose --version
```

## Tests

```sh
scripts/test.sh            # every suite, offline (fake provider server, no API keys)
scripts/test.sh tools      # only suites whose name contains "tools"
LIVE=1 scripts/test.sh     # also the checks that call real APIs (needs keys, costs a little)
```

A test is a self-checking program `tests/<name>_test.goose` (plus `tests/<name>_test.build`) that prints `ok`/`FAIL` lines and exits 1 on failure, or a shell script `tests/<name>_test.sh` that drives the built binary. Every bug fix should come with a test that fails without the fix. A shell test sources `tests/fixtures/clean_env.sh` right after `set -u`, so that settings of your shell do not reach it.

## Code layout and style

- `AGENTS.md` maps the source files (one owner module per file) and lists Goose gotchas.
- Run `goose format jgoose.goose src tests/*.goose` before committing. CI runs `goose format --check`.
- Keep public signatures in `src/` stable, prefer small diffs, and no new dependencies without discussion.

## Pull requests

1. Fork, branch from `master`, make the change with tests.
2. `scripts/test.sh` must pass, and so must CI (Linux and macOS).
3. Describe what changed and why, and link the issue. Keep one topic per PR.
4. Add a line under `## [Unreleased]` in `CHANGELOG.md` for user-visible changes.

Commit messages: imperative summary line (`fix: ...`, `tests: ...`, `docs: ...` style is fine), body explains why.

## Releases (maintainers)

Bump `VERSION` in `src/types.goose`, move the `Unreleased` changelog entries under the new version, commit, then `git tag vX.Y.Z && git push origin vX.Y.Z`. The Release workflow tests, builds, attests and publishes the archives and updates the Homebrew formula.

## Conduct

This project follows the [Code of Conduct](CODE_OF_CONDUCT.md).
