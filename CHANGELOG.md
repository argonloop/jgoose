# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- Offline test suite runner `scripts/test.sh`, unit tests for every module and an end-to-end CLI/TUI test against a fake provider.
- GitHub Actions CI (Linux, macOS) and tag-triggered releases with SHA-256 checksums and build provenance attestations.
- Homebrew tap: `brew install argonloop/tap/jgoose`.
- Speed benchmark against jcode, pi and Claude Code (`bench/`).
- Post-quantum TLS: every HTTPS connection requires hybrid ML-KEM key exchange (X25519MLKEM768), with no classical fallback. `JGOOSE_PQ_TLS=require|prefer|off` and `jgoose --tls-info`. Plain `http://` is refused except to localhost.
- TUI: drag to copy text, `/copy` for the last answer, pastel backgrounds per message kind, reasoning rows no longer make the transcript jump.
- `/orchestrate <task>`: split a task across parallel subagents, then integrate and verify the result.
- TUI: mouse wheel and Shift+arrow scrolling, a scrolled view stays put while output streams, reasoning shown as a 3-sentence summary.
- Community files: contributing guide, code of conduct, security policy, issue and PR templates.

### Fixed
- Pricing: dated Anthropic model ids (e.g. `claude-opus-4-1-20250805`) now resolve to OpenRouter prices and context windows.
- MCP: tools whose sanitized names collide are skipped instead of breaking every request with duplicate tool names.
- Web fetch: `<header>` was dropped as if it were `<head>`; tag names are matched exactly.
- Web search: a DuckDuckGo bot challenge is reported as an error instead of "no results".
- Text truncation no longer splits multi-byte characters (tool summaries, session previews, diffs with wide characters).
- Tool summaries showed `\t`/`\r` as the letters `t`/`r`.
- TUI: home-directory sibling paths were shortened to `~`; pressing "newer" in history lost the unsent draft.
- Custom commands with an empty `---` front matter block were not parsed.
- `/help` entries for `init`, `memory`, `permissions` and `plan-mode`.

## [0.3.1] - 2026-12-20

First public release: full-screen chat, headless mode (`-p`, `--json`), file/shell/search tools, undo, hooks, MCP, subagents, Anthropic, OpenAI and OpenRouter providers. macOS universal and static Linux x86_64/arm64 binaries.

[Unreleased]: https://github.com/argonloop/jgoose/compare/v0.3.1...HEAD
[0.3.1]: https://github.com/argonloop/jgoose/releases/tag/v0.3.1
