# jgoose

A rebuild of [jcode](https://github.com/1jehuang/jcode) (Rust coding agent) in the Goose language. v0.3.0.

    goose build jcode.goose          # produces ./jgoose
    jgoose                           # full-screen chat window
    jgoose --plain                   # line REPL
    jgoose -p "task" [--json] [--yes] [--model id@openrouter]   # headless, for scripts/CI

Providers: OpenRouter (all models, /model picker), OpenAI, Anthropic API keys. Model choice persists in ~/.jcode-goose/config.json.

Features
- Chat box, markdown + code highlighting, diffs, spinner with cost, exact context %, modes (Shift+Tab: normal / accept edits / plan)
- Tools: bash, read, write, edit, multiedit, grep, glob, ls, todo, webfetch, websearch, subagent (parallel child agents), MCP tools
- Input: @file (images too), Ctrl+V image paste, !shell, #memory, pasted-text collapse, Ctrl+R history
- Safety: permission prompts, /undo file checkpoints, hooks (.jgoose/hooks.json, Claude Code format), plan mode
- Reliability: retries with backoff, fallback model (/fallback), automatic compaction at 80% context
- Extensibility: MCP servers (.mcp.json, ~/.jcode-goose/mcp.json), custom slash commands (.jgoose/commands/*.md), project memory (AGENTS.md, CLAUDE.md, JGOOSE.md)
- Commands: /help lists all (model, resume, rewind, compact, undo, cost, export, mcp, hooks, init, memory, plan, commit, review, ...)

Tests: `goose build tests/<name>.goose && ./tests/<name>` (run from the repo root).
See AGENTS.md for layout, ownership and Goose gotchas.
