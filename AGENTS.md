# jcode-goose

Rebuild of jcode (https://github.com/1jehuang/jcode, Rust) in the Goose language (~/goose, docs in ~/goose/docs:
tutorial.md, reference.md, stdlib.md, "Goose for C++ and Rust Programmers Translating Common Patterns.md").
The Rust original is cloned read-only at ./upstream-ref for behavior reference (tools in upstream-ref/src/tool, providers in crates/jcode-provider-*).

Build: `goose build jcode.goose && ./jcode "prompt"` (needs a real C compiler; `goose run` does not link libcurl).
Check only: `goose check jcode.goose`.

Layout (one owner per file, keep the public signatures stable):
- jcode.goose        entry, REPL (coordinator)
- src/types.goose    shared data model jc::Block / jc::Msg / jc::Config (coordinator only)
- src/sys.goose + native/shim.h   HTTP (libcurl, blocking + streaming), subprocess, cwd (coordinator; ask before changing)
- src/agent.goose    turn loop (coordinator)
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
