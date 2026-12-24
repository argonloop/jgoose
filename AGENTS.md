# jgoose

Rebuild of jcode (https://github.com/1jehuang/jcode, Rust) in the Goose language (~/goose, docs in ~/goose/docs:
tutorial.md, reference.md, stdlib.md, "Goose for C++ and Rust Programmers Translating Common Patterns.md").
The Rust original is cloned read-only at ./upstream-ref for behavior reference (tools in upstream-ref/src/tool, providers in crates/jcode-provider-*).

Build: `goose build jgoose.goose && ./jgoose "prompt"` (needs a real C compiler; `goose run` does not link libcurl).
Check only: `goose check jgoose.goose`.

Layout (one owner per file, keep the public signatures stable):
- jgoose.goose        entry, REPL (coordinator)
- src/types.goose    shared data model jc::Block / jc::Msg / jc::Config (coordinator only)
- src/sys.goose + native/shim.h   HTTP (libcurl, blocking + streaming), subprocess, cwd (coordinator; ask before changing)
- src/agent.goose    turn loop (coordinator)
- src/doctor.goose   `jgoose doctor` report; src/dbglog.goose the JGOOSE_DEBUG_LOG request log (no secrets in either)
- src/provider.goose providers lane (Anthropic Messages API + OpenAI-compatible chat/completions, SSE streaming)
- src/tools.goose    tools lane (bash, read, write, edit, grep, glob, ls, todo)
- src/config.goose, src/session.goose, src/ui.goose   session-cli lane
A lane may add new files under src/<lane>_*.goose and import them from its own file.

Goose gotchas found so far:
- stdlib `os` functions are global (write_stdout, read_file, env, args), no `os::` prefix. `import os;`.
- Structs with varint/variable fields are frozen after construction; a fixed-capacity `u8[..N]` field keeps a struct mutable.
- Non-fixed values are not copied implicitly: use `copy(x)` when pushing a struct built from builders.
- Arrays of variable-size elements (jc::Msg[>..]) cannot be indexed, only iterated.
- A resizable field (`u8[>..]`) must be the last field of a struct.
- C side: `sl_u8` = {data,len} for `const u8[:]`, `gs_rref` + `gs_bld_append(out, p, n)` for `u8[>..]&`.

## TUI + slash commands (phase 2)
- src/tui.goose (+ src/tui_*.goose) and src/ui.goose: tui-window lane. `tui::run` is the full-screen chat window, default when stdin/stdout are a TTY (`--plain` keeps the line REPL).
  ui:: functions must route into the TUI transcript while it is active (a global flag), and `ui::poll_cancel()` must return true after Esc/Ctrl+C during a turn.
- src/commands.goose (+ src/commands_*.goose): slash-commands lane. `commands::dispatch` returns an action code the caller acts on.
- Terminal primitives in src/sys.goose: term_raw, term_size, read_byte, term_write.
- Test the TUI headlessly with tmux: `tmux new-session -d -x 120 -y 40 -s t './jgoose'; tmux send-keys -t t 'hi' Enter; tmux capture-pane -p -t t`.

## v0.3 (12 features) contracts
- types: jc::IMAGE block kind; Usage.last_input_tokens + cost_usd; Config.fallback_model + headless (fields have defaults).
- sys proc API (native/shim.h): proc_open/write/close_stdin/read/exit_code/kill/close, self_exe. See tests/proc_test.goose.
- Stub modules with fixed signatures: src/undo.goose, src/hooks.goose (agent-tools lane), src/pricing.goose (provider-cost lane),
  src/mcp.goose, src/subagent.goose (mcp-subagents lane).
- Headless: `jgoose -p "task" [--json] [--yes] [--model id@provider]` (ui-commands lane, in jgoose.goose) prints the final answer,
  or with --json one object: {"result","session","model","usage":{"input_tokens","output_tokens"},"cost_usd","is_error"}.

## Security

- Post-quantum by default, and no change may weaken that default. New crypto and new connections use ML-KEM or ML-DSA, with no silent classical fallback.
- The only exceptions are the ones the README documents: the `JGOOSE_PQ_TLS=prefer|off` opt-outs, plain http to localhost, and classical WebPKI server certificates. Ask before adding another.
- Guides: ~/dev/factory/TSF/tsf-post-quantum-migrator
