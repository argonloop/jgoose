# jgoose

**A terminal coding agent, rebuilt from [jcode](https://github.com/1jehuang/jcode) in the [Goose](https://github.com/aardappel/goose) language.**

It is one small native binary with a full-screen chat, file and shell tools, MCP, subagents, and every model on OpenRouter.

```
 ╭──────────────────────────────────────────────────────────────────────╮
 │    __     jgoose v0.3.1                                              │
 │  >(o )___ model openrouter · deepseek/deepseek-v4.1-flash-1214       │
 │   ( ._> / cwd   ~/code/my-app                                        │
 │    `---'  session 20261220-072355-c347                               │
 │                                                                      │
 │ Tips:                                                                │
 │  · @ to attach files, ! to run shell, # to save a memory             │
 │  · Shift+Tab cycles normal / accept edits / plan mode                │
 │  · Ctrl+R searches history, /resume picks a past session             │
 ╰──────────────────────────────────────────────────────────────────────╯

╭──────────────────────────────────────────────────────────────────────────╮
│ ❯ Ask jgoose anything · / commands · @ files · ! shell · # memory        │
╰──────────────────────────────────────────────────────────────────────────╯
  ● normal (shift+tab to cycle)    ◔ 0% ctx · ? / for commands · ctrl+r history
```

## Install

**macOS** (one universal binary for Apple silicon and Intel, macOS 12 or later) and **Linux** (x86_64 and arm64, statically linked, so it runs on any distro with no dependencies):

```sh
# from a checkout with built binaries in dist/
./install.sh

# or from a downloaded archive
./install.sh jgoose-0.3.1-linux-x86_64.tar.gz

# or straight from GitHub releases
curl -fsSL https://raw.githubusercontent.com/Marius-prog/jcode-goose/main/install.sh | sh
```

The installer picks the right archive for your OS and CPU and checks it against `SHA256SUMS`. It installs to `~/.local/bin/jgoose`. Set `JGOOSE_INSTALL_DIR` to install somewhere else, `JGOOSE_REPO` to download from a different `owner/repo`, and `JGOOSE_VERSION` to pin a release.

Then set a key and run it:

```sh
export OPENROUTER_API_KEY=sk-or-...     # or ANTHROPIC_API_KEY / OPENAI_API_KEY
jgoose
```

## Usage

```sh
jgoose                                  # full-screen chat (default in a terminal)
jgoose --plain                          # simple line REPL
jgoose "fix the failing test"           # start the chat with a first prompt
jgoose --resume 20261220-072355-c347    # continue a saved session

# headless, for scripts and CI
jgoose -p "summarize src/" 
jgoose -p "bump the version" --yes --json
git diff | jgoose -p - --model anthropic/claude-sonnet-5.5@openrouter
```

`--json` prints one object: `{"result", "session", "model", "usage": {"input_tokens", "output_tokens"}, "cost_usd", "is_error"}`.

| Flag | |
|---|---|
| `--provider P` | `openrouter`, `anthropic` or `openai` |
| `--model M` | model id, or `id@provider` |
| `-p PROMPT` | headless: print only the final answer (`-` reads stdin) |
| `--json` | headless, JSON output |
| `--yes`, `-y` | run every tool without asking |
| `--mode M` | `normal`, `auto-edit` or `plan` |
| `--allow T,..` | tools allowed without asking, e.g. `bash,write` |
| `--resume ID`, `--sessions` | continue or list saved sessions |

## Features

**Chat window.** Markdown with syntax-highlighted code, colored diffs for every edit, a live spinner with token count and cost, and an exact context-usage meter. It handles wide characters (CJK, emoji) and resizes live. Esc or Ctrl+C stops a turn, including a running shell command.

**Models.** `/model` opens a searchable picker over every OpenRouter model (context size and price per model) plus direct Anthropic and OpenAI models. Your choice is saved. Failed requests retry with backoff, and `/fallback` names a second model to switch to when the first keeps failing.

**Tools.** `bash`, `read`, `write`, `edit`, `multiedit`, `grep`, `glob`, `ls`, `todo`, `webfetch`, `websearch`, `subagent` (up to 6 parallel child agents) and any tools from your MCP servers.

**Input.** `@file` attaches files and images, Ctrl+V pastes a clipboard image, `!cmd` runs a shell command and keeps its output as context, `#note` saves a memory to `JGOOSE.md`. Large pastes collapse to a single tag. Ctrl+R searches prompt history.

**Safety.**
- Three modes, cycled with Shift+Tab: *normal* asks before shell commands and edits, *accept edits* allows file edits, *plan* is read-only.
- File tools only write inside the working directory, and never to jgoose's own config or hooks.
- `/undo` restores every file the last turn changed.
- Writes are atomic.
- Subagents inherit your permission mode and never get more rights than you gave.
- Project hooks from a cloned repo don't run until you approve them with `/hooks trust`.

**Long sessions.** Sessions are saved automatically, with `/resume`, `/rewind`, `/export` to markdown, and `/cost`. The conversation is compacted automatically at 80% of the context window.

**Extending it.**
- MCP servers over stdio or HTTP: `.mcp.json` in the project, or `~/.jcode-goose/mcp.json`.
- Custom slash commands: `.jgoose/commands/<name>.md`, using `$ARGUMENTS`, `$1`, `$2`, ...
- Hooks in Claude Code format: `.jgoose/hooks.json` or `~/.jcode-goose/hooks.json`, with `PreToolUse` and `PostToolUse` events.
- Project instructions from `AGENTS.md`, `CLAUDE.md` and `JGOOSE.md`. `/init` writes one for you.

## Slash commands

Type `/help` for the full list, or `/help <command>` for details.

| | |
|---|---|
| Session | `/clear` `/resume` `/sessions` `/rewind` `/save` `/rename` `/export` `/compact` `/info` `/cost` `/usage` |
| Model | `/model` `/fallback` `/effort` `/fast` `/auth` `/config` |
| Work | `/plan` `/plan-mode` `/review` `/commit` `/commit-push` `/fix` `/improve` `/refactor` `/btw` `/todos` `/git` |
| Safety | `/undo` `/permissions` `/hooks` `/hooks trust` |
| Project | `/init` `/memory` `/mcp` `/context` |

## Configuration

`~/.jcode-goose/config.json` (written by `/model` and `/fallback`):

```json
{
  "provider": "openrouter",
  "model": "deepseek/deepseek-v4.1-flash-1214",
  "max_tokens": 8192,
  "fallback_model": "anthropic/claude-sonnet-5.5@openrouter"
}
```

Environment variables: `OPENROUTER_API_KEY`, `ANTHROPIC_API_KEY` and `OPENAI_API_KEY` for keys. `JCODE_PROVIDER`, `JCODE_MODEL` and `JCODE_BASE_URL` override the config file, with any OpenAI-compatible endpoint accepted as the base URL. `JCODE_HOME` changes the data directory, which defaults to `~/.jcode-goose`. On Linux, `SSL_CERT_FILE` points to a custom CA bundle.

## Building from source

You need [Goose](https://github.com/aardappel/goose), a C compiler and libcurl.

```sh
goose build jcode.goose && ./jgoose      # dev build for this machine
goose check jcode.goose                  # typecheck only

scripts/release.sh                       # all release archives into dist/
scripts/release.sh macos                 # just the macOS universal binary (needs Xcode CLT)
scripts/release.sh linux                 # static Linux x86_64 + arm64 (needs Docker)
```

The release build turns the program into one portable C file (`goose -o jgoose.c --standalone`). On macOS it compiles that for arm64 and x86_64 and joins them with `lipo`. For Linux it compiles in Alpine containers against a static libcurl and OpenSSL.

Tests are self-checking programs in `tests/`. Build one and run it from the repo root: `goose build tests/tools_test.goose && ./tests/tools_test`. See `AGENTS.md` for the source layout and Goose notes.

## Credits

jgoose rebuilds [jcode](https://github.com/1jehuang/jcode) by Jeremy Huang (MIT), following its tools, providers and slash commands.
