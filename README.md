# jgoose

[![CI](https://github.com/argonloop/jgoose/actions/workflows/ci.yml/badge.svg)](https://github.com/argonloop/jgoose/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/argonloop/jgoose)](https://github.com/argonloop/jgoose/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/argonloop/jgoose/total)](https://github.com/argonloop/jgoose/releases)
[![License: MIT](https://img.shields.io/github/license/argonloop/jgoose)](LICENSE)
[![Platforms](https://img.shields.io/badge/platforms-macOS%20%7C%20Linux-informational)](#install)

**A terminal coding agent written in the [Goose](https://github.com/aardappel/goose) language.**

It is one small native binary with a full-screen chat, file and shell tools, MCP, subagents, and every model on OpenRouter.

![jgoose demo: a turn that writes a file after a permission prompt](docs/demo.gif)

```
 ╭──────────────────────────────────────────────────────────────────────╮
 │    __     jgoose v0.6.0                                              │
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

## Speed

Compared with jcode, pi and Claude Code on the same prompt and model (Claude Haiku 4.5, Apple M1 Max): jgoose starts in 4.8 ms, finishes a headless turn in 0.83 s, peaks at 9.5 MB of memory and installs as a 0.9 MB binary.

![Speed benchmark: jgoose vs jcode vs pi vs Claude Code](bench/results.png)

Method, raw numbers and the editable Excalidraw file are in [`bench/`](bench/README.md).

## Install

**macOS** (one universal binary for Apple silicon and Intel, macOS 12 or later) and **Linux** (x86_64 and arm64, statically linked, so it runs on any distro with no dependencies):

One line, straight from the latest GitHub release:

```sh
curl -fsSL https://raw.githubusercontent.com/argonloop/jgoose/master/install.sh | sh
```

With Homebrew (macOS and Linux):

```sh
brew install argonloop/tap/jgoose
```

Pin a version or pick the install directory:

```sh
curl -fsSL https://raw.githubusercontent.com/argonloop/jgoose/master/install.sh | JGOOSE_VERSION=0.6.0 JGOOSE_INSTALL_DIR=/usr/local/bin sh
```

<!-- coderabbit-ai-generated:v1 -->

<!-- coderabbit-ai-generated-section:v1:70d4631e5c206adf5378158d43a33965591416a6831407a2fa8f497757f3b808 -->

To install an archive you built with `scripts/release.sh` or downloaded yourself, pass its path explicitly:

```sh
./install.sh dist/jgoose-0.6.0-linux-x86_64.tar.gz
```

With no archive argument, the installer downloads the release archive for your OS and CPU. Set `JGOOSE_REPO` to download from a different `owner/repo` and `JGOOSE_VERSION` to pin the download. The installer requires a matching entry in `SHA256SUMS` before extraction. For local installs, keep `SHA256SUMS` beside the archive. It installs to `~/.local/bin/jgoose` by default; set `JGOOSE_INSTALL_DIR` to change the destination.

<!-- /coderabbit-ai-generated:v1 -->

Then set a key and run it:

```sh
export OPENROUTER_API_KEY=sk-or-...     # or ANTHROPIC_API_KEY / OPENAI_API_KEY
jgoose
```

For Claude subscription OAuth, install [Claude Code](https://code.claude.com/docs/en/setup),
start `jgoose`, and run `/login claude`. Already signed in? Use `/model sonnet@claude`.
The CLI handles OAuth and inference; `/auth` checks status. [Details](docs/oauth.md#claude).

### Updating

From 0.6.1 on, one command updates jgoose the way it was installed, with Homebrew or with the installer into the same folder:

```sh
jgoose update                    # asks first when it runs the installer; --yes skips the question
```

It always gets the latest `argonloop/jgoose` release. A copy next to its source or renamed to something other than `jgoose` is left alone, but one you built and moved elsewhere is replaced like any other.

An older version is updated the way you installed it: run the `curl` line above again, without `JGOOSE_VERSION` and with the same `JGOOSE_INSTALL_DIR` if you set one, or `brew update && brew upgrade jgoose`. In a source checkout, run `git pull && goose build jgoose.goose`. Your sessions, settings and keys stay. Restart open jgoose windows afterwards, and check with `jgoose --version`.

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

`--json` prints one object: `{"result", "session", "model", "usage": {"input_tokens", "output_tokens"}, "cost_usd", "is_error", "session_saved"}`. `session_saved` is false when the conversation could not be written to disk.

`--stream-json` prints one event per line: `start`, `text` (a piece of the reply), `tool_start`, `tool_end`, `retry` (the reply starts again, so text may repeat) and last `result`, with the same fields as `--json`. `result` always holds the complete final answer.

| Flag | |
|---|---|
| `--provider P` | `openrouter`, `anthropic`, `claude` (OAuth via CLI) or `openai` |
| `--model M` | model id, or `id@provider` |
| `-p PROMPT` | headless: print only the final answer (`-` reads stdin); in a terminal, text is shown as it arrives |
| `--json` | headless, JSON output |
| `--stream-json` | headless, one JSON event per line while the reply arrives |
| `--yes`, `-y` | run every tool without asking (see [injection guard](#injection-guard) for the exception) |
| `--no-guard` | let `--yes` cover risky actions even after untrusted text was read |
| `--until CMD` | not finished until `CMD` exits 0, then a receipt is written (`--until-max N` attempts, default 10) |
| `--mode M` | `normal`, `auto-edit` or `plan` |
| `--allow T,..` | tools allowed without asking, e.g. `bash,write`; `read` covers files outside the project, `webfetch` every site (`read:/dir` and `webfetch:https://host` cover one) |
| `--resume ID`, `--sessions` | continue or list saved sessions |

### Scripting

```sh
git diff | jgoose -p "review this" --json          # piped stdin (up to 200 KB) is attached to the task
jgoose watch 'src/*.goose' -p "run the tests and fix failures" --yes   # rerun on every change, Ctrl+C stops
jgoose hook install pre-commit                      # review `git diff --cached`; a reply starting with BLOCK stops the commit
jgoose hook uninstall pre-commit                    # never touches a hook jgoose did not write (unless --force)
jgoose ssh devbox -p "check disk usage"             # copies (same OS/arch) or installs jgoose on devbox, runs it there
jgoose ssh --forward-keys devbox                    # also sends your API key env vars (they travel over ssh)
```

## Features

**Chat window.** Markdown with syntax-highlighted code, colored diffs for every edit, a live spinner with token count and cost, and an exact context-usage meter. It handles wide characters (CJK, emoji) and resizes live. Esc or Ctrl+C stops a turn, including a running shell command.

**Models.** `/model` opens a searchable picker over every OpenRouter model (context size and price per model) plus direct Anthropic and OpenAI models. Your choice is saved. Failed requests retry with backoff, and `/fallback` names a second model to switch to when the first keeps failing. `/effort low|medium|high` sets how hard the model thinks, and `/effort off` goes back to the model's default. It applies to models on OpenRouter and OpenAI, not to the Anthropic API or the Claude subscription, and is saved in `config.json`.

**Workspace.** Type `/ui` to preview all three workspaces with ↑/↓. Enter saves the selection, Esc cancels, and `1`–`3` switch directly. Each preset pairs a layout, palette and activity indicator. In plain mode `/ui` lists the choices.

| Shortcut | Workspace | Best for |
|---|---|---|
| `1` · `/ui focus` | Focus · mint | Quiet reading, a bounded text column, clickable tool previews and a context meter. Default for new users. |
| `2` · `/ui minimal` | Minimal · mist | Compact chat and one-line tool calls. Recent edits, diffs and tests open beside it, `Ctrl+B` hides them. |
| `3` · `/ui swarm` | Swarm · lavender | Parallel agents, progress, costs and a checklist alongside chat. |

`Ctrl+O` toggles successful tool previews; failures stay visible. In Minimal and Swarm, click a row or press `Ctrl+N` / `Ctrl+P` to select an edit or agent. `Ctrl+B` toggles the panel. Below 96 columns the panel stacks above chat; below 18 rows it hides. Edits show the last 32 successful writes and edits, not a Git working tree diff. In Minimal the panel appears once there is an edit or a test run to show. The selection is saved as `tui` in `config.json`. Older chat layouts still load until you choose a preset.

`/ui light` and `/ui dark` switch the colors of the three workspaces. Until you choose, jgoose asks the terminal for its background and uses the matching colors, or dark when the terminal does not answer. Your choice is saved as `appearance` in `config.json`. The older layouts are always dark.

**Tools.** `bash`, `read`, `write`, `edit`, `multiedit`, `grep`, `glob`, `ls`, `todo`, `webfetch`, `websearch`, `subagent` (up to 64 child agents per call, 12 at once by default) and any tools from your MCP servers.

**Input.** `@file` attaches files and images, Ctrl+V pastes a clipboard image, `!cmd` runs a shell command and keeps its output as context, `#note` saves a memory to `JGOOSE.md`. Large pastes collapse to a single tag. Enter during a turn queues the message and sends it when the turn completes; after a cancel, an error or a denied tool call it goes back into the composer. Slash commands can't be queued. Ctrl+R searches prompt history. The transcript scrolls with the mouse wheel, PgUp/PgDn and Shift+↑↓. Home and End on an empty prompt jump to the top and bottom, and a scrolled view stays put while new output streams in. Drag over any text with the mouse to copy it (it goes to the clipboard when you let go), or use `/copy` for the last answer. Shift+drag (Option+drag in iTerm2) still uses the terminal's own selection, and `JGOOSE_MOUSE=0` turns mouse capture off. Messages, reasoning, tool calls, notes and errors sit on their own pastel backgrounds, and model reasoning is shown as a fixed-height 3-sentence summary so the text above it stays still.

**Safety.**
- Three modes, cycled with Shift+Tab: *normal* asks before shell commands and edits, *accept edits* allows file edits, *plan* is read-only. A change during a turn applies from the next tool call on; subagents that are already running keep their mode.
- Reading outside the working directory (`read`, `grep`, `glob`, `ls`) and `webfetch` ask in every mode. You can allow a folder or a site for the session. A redirect to another site asks again. `--yes` skips these questions, and `-p` runs refuse unless `--allow` covers them.
- File tools only write inside the working directory, and never to jgoose's own config or hooks.
- `/undo` restores every file the last turn changed.
- Writes are atomic.
- Subagents inherit your permission mode and never get more rights than you gave.
- Project hooks from a cloned repo don't run until you approve them with `/hooks trust`.

**Long sessions.** Sessions are saved automatically, with `/resume`, `/rewind`, `/export` to markdown, and `/cost`. The conversation is compacted automatically at 80% of the context window. Requests to Claude models use prompt caching, so the unchanged start of a conversation is billed at the lower cache price; `/cost` counts it that way. `JGOOSE_PROMPT_CACHE=0` turns it off.

**Extending it.**
- MCP servers over stdio or HTTP: `.mcp.json` or `.jgoose/mcp.json` in the project, or `~/.jgoose/mcp.json`. Project files start only after you review them and run `/mcp trust` (again after any change).
  When their descriptions are large (over about 6 KB), they are not sent with every request: the model sees a list of the servers and loads one with `load_tools` when it needs it. `JGOOSE_TOOLS=all` sends everything, `JGOOSE_TOOLS=lazy` always loads on demand.
- Custom slash commands: `.jgoose/commands/<name>.md`, using `$ARGUMENTS`, `$1`, `$2`, ...
- Hooks in Claude Code format: `.jgoose/hooks.json` or `~/.jgoose/hooks.json`, with `PreToolUse` and `PostToolUse` events. A hook that cannot start, times out (60 s) or exits with another code than 0 or 2 is reported, and the call goes ahead. Add `"required": true` to a `PreToolUse` hook to block the call instead.
- Project instructions from `AGENTS.md`, `CLAUDE.md` and `JGOOSE.md`. `/init` writes one for you.

## How it works

![How a coding turn runs: prompt to front end, agent loop, provider client and LLM APIs; tool calls pass the permission gate and hooks to tool dispatch, which edits the workspace, calls MCP servers, fetches the web or spawns subagents](docs/jgoose-how-a-coding-turn-runs.png)

A prompt goes from the front end (TUI, REPL or headless) to the agent loop, which streams the history to the model. Each tool call passes the permission gate and hooks before tool dispatch runs it against the workspace, an MCP server, the web or a subagent. Sessions and config live in `~/.jgoose`.

## Slash commands

Type `/help` for the full list, or `/help <command>` for details.

| | |
|---|---|
| Session | `/clear` `/resume` `/sessions` `/rewind` `/save` `/rename` `/export` `/copy` `/compact` `/info` `/cost` `/usage` |
| Model | `/model` `/effort` `/fallback` `/auth` `/login` `/logout` `/config` |
| Workspace | `/ui` |
| Work | `/plan` `/plan-mode` `/review` `/commit` `/commit-push` `/fix` `/improve` `/refactor` `/shed` `/orchestrate` `/btw` `/todos` `/git` |
| Safety | `/undo` `/permissions` `/guard` `/rules` `/hooks` `/hooks trust` |
| Unattended | `/until` `/receipt` `/jobs` |
| Project | `/init` `/memory` `/mcp` `/mcp trust` `/context` |

`/orchestrate <task>` makes the agent a coordinator: it splits the task into independent parts with disjoint files, runs them in parallel subagents (up to 64 tasks, 12 at once by default), then checks every report and verifies the combined result with your builds and tests.

`/shed <dependency>` drops a library you use only a little of: the agent pins the behavior of the functions in use with tests, writes small replacements, removes the library and runs your tests again. It needs a clean git worktree and passing tests, stops when you use more than a few functions, and commits nothing. Cryptography, TLS, keys and sign-in libraries are refused. The replacement is yours to maintain.

### Branching and trying approaches

- `/branch [N]` forks the session at user message N (default: the latest) into a new session and switches to it. `/resume <old id>` goes back. `/branch list` shows the branch tree.
- `/try <approach A> | <approach B>` (2 to 4 approaches) needs a clean git repo. Each approach runs as a headless child jgoose in its own worktree (`.jgoose-try/<n>`, branch `jgoose-try/<n>`), all in parallel, with your last prompt as the goal. You get status, changed files and cost per approach.
- `/compare` shows that summary again, `/compare <n>` the diff of approach n, `/compare keep <n>` merges it into the current branch (never forced, refused if you have uncommitted work) and removes all try worktrees, `/compare drop` removes them without merging.

## Unattended work

### Injection guard

Web pages, search results, MCP servers and files outside the project can contain instructions meant for the model. Once a session has read any of these, `--yes`, "don't ask again" and saved rules no longer cover shell commands, subagents, MCP tools, new sites or outside reads. Those ask again, and `-p` runs refuse them.

Two things still run without a question: edits inside the project, and commands the sandbox fully contains. From that point the sandbox also makes every `.git` read-only, so an unattended run cannot commit after it read a web page. `/guard` shows the state, `/guard trust` trusts this session again, `/guard off` or `--no-guard` turns it off.

Not covered: text inside the project itself (for example a cloned repo's README), and unsandboxed commands that fetch text in a way jgoose does not recognize (it looks for `curl`, `wget` and `gh`). On Linux, projects with submodules or without their own `.git` folder ask instead of running contained, and other repositories nested in the project are not protected.

### Proof of done

```sh
jgoose -p "fix the failing test" --yes --until "npm test"
jgoose receipt                       # list receipts
jgoose receipt verify <file>         # signature, and whether the audit log contains the run
```

The model cannot finish until the command passes: each failure goes back to it with the output. Then jgoose writes a receipt with the task, the check, the attempts, the cost and the changed files, signed if you have keys (`jgoose keys init`). In a chat, use `/until <command>` and `/until off`.

### Replay, earned rules, background runs, fleet

```sh
jgoose replay <session> --model A,B --runs 2 --until "npm test"   # rerun a past task, compare result, cost and time
jgoose bg -p "upgrade the dependencies" --yes --until "npm test"  # keeps running after you close the terminal
jgoose jobs                                                       # also: jobs show|log|stop|resume|remove <id>
jgoose fleet --hosts a,b --task "fix X" --task "fix Y"            # one task per machine over ssh
jgoose fleet --hosts a,b --split 4 -p "port the module"           # or let jgoose split the job
```

- **Replay** runs in temporary worktrees from the commit the session started at. Your working tree is not touched. Patches are kept in `~/.jgoose/replays`.
- **Earned rules.** After you approve the same command 5 times in a row in a project, the question offers to always allow exactly that command there. `/rules` lists them and `/rules remove <n>` deletes one. Needs OpenSSL 3.5.
- **Background runs** start again after a crash and continue from their saved steps. After a restart of the machine they show as `interrupted`, and `jgoose jobs resume` continues them.
- **Fleet** brings every result back as a local branch, `jgoose-fleet/<run>/<n>`. Nothing is merged for you. `--forward-keys` sends your API keys to the hosts over ssh.
- **`/try --check "npm test" a | b`** runs the check on every approach and suggests the cheapest one that passes. `/compare keep best` merges it.

### Compiled sessions

A session that worked can become a job of fixed steps, so doing it again asks the model only where text has to be understood.

```sh
jgoose compile 20261223-101010-ab12                # writes the job and proves it on the session's own inputs
jgoose compile run idea-page url=https://... title="A talk"
jgoose compile list                                # also: show, approve, remove
```

- A job has four kinds of steps. `fetch` downloads through jgoose's own connection, `run` is a shell command in the strict sandbox (no network, no API keys), `ask` is one model request without tools, and `write` fills a template.
- It is kept only if it makes the session's files again from the session's inputs: byte for byte without `ask` steps, otherwise the same file names, a similar size and the same kinds of HTML elements. Compiling costs up to three model requests plus the `ask` steps of each try (`--budget`, default $1).
- Files reach your project only after every step and the job's check passed. When something fails, for example because a page changed its format, nothing is written and the agent does the work from the session's prompts. `--no-fallback` stops instead. The agent run costs what a normal session costs.
- A job from a session that read untrusted content (any web page) runs only after you read it and ran `jgoose compile approve`. A job edited by hand needs approval again.
- A URL can hold only your inputs, never something a step found out, and downloads that need another program (such as yt-dlp) cannot be a step. Such sessions do not compile.

### Benchmarks and self-improvement

```sh
jgoose bench run --repeat 3 --model deepseek/deepseek-v4.1-flash@openrouter --budget 2   # every task in bench/tasks, 3 runs each
jgoose bench compare before.jsonl after.jsonl      # better, worse, same or unclear (exit 0, 1, 0, 2)
jgoose bench collect                               # failed sessions you could turn into tasks
jgoose bench collect --make <session> my-task      # writes ~/.jgoose/bench/tasks/my-task; you write its check
jgoose improve --budget 5                          # asks jgoose for one change to its own source, keeps it only if better
jgoose tune --budget 3                             # other prompt wordings for this project, kept only if better
jgoose tune --list                                 # the past tasks it would measure on; runs no model
```

- A **task** is a folder with `prompt.txt`, `check.sh` (exit 0 means done) and `repo/`, the starting files. Each run copies `repo/` into a fresh temporary folder, runs jgoose there with `--yes` in the sandbox, then runs `check.sh` from the task folder, so the agent cannot change the check.
- A task **passes** when most of its runs pass. **Worse** means a task that passed now fails, or fewer tasks pass. **Better** means more tasks pass with none lost, or the same tasks pass at least 5% cheaper. The cost compared is one run of every task at its median cost, so cheap tasks cannot hide a costly one. A cost more than 5% higher is **unclear**.
- What nobody observed is never scored. A repeat the budget skipped, a check that was not run, a task only one of the two files has and a run that left no result (so no cost) are unknown. A verdict has to hold whichever way they went, otherwise it is **unclear**. `compare` gives no verdict (exit 1) when a file holds no run at all.
- A check runs what the model wrote. After a run that may have read untrusted content (see [injection guard](#injection-guard)), it runs only where the [sandbox](#sandbox) keeps it off the network and away from other programs. Elsewhere the check is not run and the run is reported as not judged. What a run reports (its cost, whether it read untrusted content) is kept in the jgoose home, where the run cannot write. A run that leaves no result counts its whole share of `--budget`. A run ends when bench does, so no agent goes on spending after Ctrl+C or after bench is killed. After a plain `kill` or a closed terminal, a command an agent had already started still runs to its own end. A killed bench cannot remove its folders, so the next bench in that home does.
- `bench/tasks` holds five small starter tasks. Tasks made from your own sessions go to `~/.jgoose/bench/tasks`, outside the repository, because they contain your code.
- **tune** measures on this project's past sessions that ended with an `--until` check, or on `--tasks DIR`, and needs at least four. Every second task is held back: the model that writes the wordings never sees it. A wording is kept only when `bench compare` calls it better and it is not worse on the held-back tasks. It is stored in `~/.jgoose/tuned`, never in the repository. `jgoose tune show` prints it, `jgoose tune off` removes it, and `JGOOSE_TUNED=off` ignores it for one run. With few tasks the result can still fit only those tasks.
- **improve** works in two worktrees of the current commit. It refuses a change that touches `tests/`, `bench/` or `.github/`, and keeps a better change as a local branch `improve/<id>`. Nothing is pushed or merged. 20% of `--budget` goes to the change, 40% to each bench. The change is built and run outside the sandbox, so one proposed by a session that read untrusted content is dropped before it is built.

## Sandbox

Shell commands run by the bash tool can be sandboxed. It is on by default with `--yes` (auto-approve) and off otherwise.

- `--sandbox` / `--no-sandbox`, or `JGOOSE_SANDBOX=on|off|net` (`net` = sandbox with network allowed). Flag beats env beats the default.
- `/sandbox on|off|net|status` changes the mode for the session and shows the backend.
- When on, commands may write only under the project dir and the temp dirs, never the jgoose home (`~/.jgoose`), and IP networking is blocked. Reads are allowed everywhere.
- Backends: macOS `sandbox-exec` (generated SBPL profile), Linux `bwrap` (read-only `/`, writable binds, `--unshare-net`), or `unshare -rn` (network only, mode `on`). Backends must be installed in a protected system directory (`/usr/bin` or Linux `/bin`) outside the writable paths. If no trusted backend can enforce the mode, shell commands are blocked until you change the mode or explicitly disable the sandbox.
- Subagents inherit the mode through `JGOOSE_SANDBOX`. `/try` approaches run without asking, so they are sandboxed unless you chose a mode yourself. A blocked command's output ends with a `[sandbox]` note saying how to allow it.

Not covered: reads (secrets in `~/.ssh` etc. are readable), MCP servers, hooks and subagent processes themselves (only bash-tool style `jc_run` commands are wrapped), the built-in write/edit tools (they run in-process), unix-socket access (e.g. a Docker socket), and data sent through allowed writable dirs. With the `unshare` fallback file writes are not restricted; for that reason an unattended run (`--yes`) blocks shell commands instead of using it, unless you set `JGOOSE_SANDBOX_UNSHARE=1`.

## Configuration

`~/.jgoose/config.json` (written by `/model`, `/effort`, `/fallback` and `/ui`):

```json
{
  "provider": "openrouter",
  "model": "deepseek/deepseek-v4.1-flash-1214",
  "max_tokens": 8192,
  "fallback_model": "anthropic/claude-sonnet-5.5@openrouter"
}
```

`context_window` (or `JGOOSE_CONTEXT_WINDOW`) is the model's context size in tokens. Set it for a local model, whose window jgoose cannot look up: the conversation is then compacted at 80% of it like for any other model. Without it jgoose still compacts and repeats the request once when the provider answers that the context is full.

`max_tokens` is the reply limit a session starts with. When a reply is cut off at it, which is common with models that think first, jgoose raises the limit (up to 65,536) for the rest of the session and repeats or continues the reply.

Environment variables: `OPENROUTER_API_KEY`, `ANTHROPIC_API_KEY` and `OPENAI_API_KEY` for keys. These keys are for jgoose's own requests: commands the model runs, hooks and MCP servers do not get them (an MCP server gets the variables of its own `env` block). `JGOOSE_KEEP_KEYS=1` passes them on. `JGOOSE_PROVIDER`, `JGOOSE_MODEL` and `JGOOSE_BASE_URL` override the config file, with any OpenAI-compatible endpoint accepted as the base URL. `JGOOSE_HOME` changes the data directory, which defaults to `~/.jgoose`. `SSL_CERT_FILE` points to a custom CA bundle. `JGOOSE_PQ_TLS` sets the post-quantum TLS policy (see below). `NO_COLOR`, set to any non-empty value, turns colors off in the chat window and in plain mode.

### Local models, spend cap and model router

- **Local models.** `--provider local` (alias `ollama`) talks to Ollama's OpenAI-compatible API at `http://localhost:11434/v1` (`JGOOSE_BASE_URL` overrides). No API key is needed and the cost is 0. `/local` lists the installed models, `/local <model>` switches to one, and the `/model` picker includes them when the server answers.
- **Budget.** `--budget <usd>`, `JGOOSE_BUDGET=<usd>` or `"budget": <usd>` in config.json caps the session's spend. Once the cost reaches the cap, jgoose stops the turn before sending another request. `/budget <usd> | off | status` changes it, and `/cost` shows what is left.
- **Router.** `/router on|off`, `JGOOSE_ROUTER=1` or `"router": true` sends short, simple prompts to a cheap model and everything else to the strong one. "Everything else" means prompts over 400 characters, prompts that mention plan, design, debug, refactor or architect, any request after a tool error in the turn, and contexts over about 24k characters. `router_cheap` and `router_strong` in config.json pick the models. The defaults are `deepseek/deepseek-v4-flash` on OpenRouter, `claude-haiku-5-5` on Anthropic, `gpt-5.4-nano` on OpenAI, and the current model as the strong one. Local models have no cheap tier. jgoose prints the model it switches to.

## Post-quantum TLS

Every HTTPS connection jgoose makes (model providers, MCP over HTTP, web fetch and search, pricing) agrees its session keys with a hybrid post-quantum key exchange: X25519MLKEM768, which pairs classical X25519 with ML-KEM-768 (FIPS 203). Prompts, code and API keys recorded in transit today stay unreadable even to a future quantum computer ("harvest now, decrypt later").

This is enforced, not just offered. jgoose offers only ML-KEM groups, so a server without them fails the handshake and the request is refused with a hint. Plain `http://` is refused except to localhost. A build whose TLS library has no ML-KEM (macOS system libcurl uses LibreSSL) refuses HTTPS instead of falling back. Anthropic, OpenAI and OpenRouter support it. Some sites, such as github.com at the time of writing, do not, which affects `webfetch` of those sites.

`jgoose update` is an exception: github.com does not support ML-KEM yet, so the installer it runs downloads the release with your system's `curl` over classical TLS and checks its SHA-256. jgoose says so and asks first. Homebrew uses its own connections.

```sh
jgoose --tls-info                # TLS library and the active policy
JGOOSE_PQ_TLS=prefer jgoose      # offer ML-KEM first, accept classical key exchange
JGOOSE_PQ_TLS=off jgoose         # TLS library defaults, plain http allowed
```

Server certificates are still the classical WebPKI chain (RSA or ECDSA), because public CAs do not issue ML-DSA certificates yet. That only matters to an attacker who can break those keys during the connection, not to one decrypting recordings later. Sessions are stored unencrypted unless you create keys (below).

### Sessions at rest, signatures and the audit log

```sh
jgoose keys init        # or /keys init: ML-KEM-768 + ML-DSA-65 keys in ~/.jgoose/keys (dir 0700, private keys 0600)
jgoose keys show        # or /keys: algorithms, SHA-256 fingerprints of the public keys, paths
jgoose audit verify     # or /audit verify [session]: recompute the tool-call hash chain
```

Once keys exist (or with `JGOOSE_ENCRYPT=1`, which creates them), every saved session is written as `<id>.json.pqe` instead of plain JSON: a fresh ML-KEM-768 encapsulation, HKDF-SHA256 to derive an AES-256-GCM key, and the JSON sealed under it. The versioned header (magic, KEM ciphertext, IV) is bound as associated data, so flipping any byte makes the load fail. Each saved file also gets a detached ML-DSA-65 signature (`.sig`), and loading warns when it does not verify. Plain `.json` sessions still load, and `--sessions` and `/resume` work with both.

Every tool call is appended to `~/.jgoose/audit/<session>.jsonl` as `{ts, tool, input_sha256, output_sha256, is_error, prev, hash}` with `hash = SHA-256(prev || line)`. `/audit` shows the last entries, and `/audit verify` reports the first modified, removed or reordered record. With keys, the chain head is signed with ML-DSA, which also catches records cut off the end.

Caveats. The private keys live on the same disk, unencrypted, under the same account. The encryption therefore protects session files that are copied, synced or backed up without `~/.jgoose/keys`; it does not protect against anyone who can read your account's files. The same holds for signatures and the audit log: they detect accidental or third-party edits, but someone with your account can re-sign. Only file contents are encrypted, not names, sizes or timestamps. `/keys init --force` replaces keys and leaves older sealed sessions unreadable. These features need OpenSSL 3.5 or newer; a build against an older libcrypto reports them as unavailable. If keys exist or `JGOOSE_ENCRYPT=1` is set, the save fails when encryption cannot be completed. Without either, sessions are saved as plain JSON.

## Building from source

You need [Goose](https://github.com/aardappel/goose), a C compiler and libcurl built against OpenSSL 3.5 or newer for post-quantum TLS. On macOS, `brew install curl`: `jgoose.build` links Homebrew curl when it is installed. Release binaries link static OpenSSL and libcurl.

```sh
goose build jgoose.goose && ./jgoose      # dev build for this machine
goose check jgoose.goose                  # typecheck only

scripts/release.sh                       # all release archives into dist/
scripts/release.sh macos                 # just the macOS universal binary (needs Xcode CLT)
scripts/release.sh linux                 # static Linux x86_64 + arm64 (needs Docker)
```

The release build turns the program into one portable C file (`goose -o jgoose.c --standalone`). On macOS it compiles that for arm64 and x86_64 and joins them with `lipo`. For Linux it compiles in Alpine containers against a static libcurl and OpenSSL.

Tests are self-checking programs in `tests/`. Run them all from the repo root with `scripts/test.sh` (or `scripts/test.sh <name>` for one suite). They work offline: `tests/cli_test.sh` drives the real binary against a fake provider. `LIVE=1 scripts/test.sh` also runs the checks that call real APIs.

CI (`.github/workflows/ci.yml`) runs the suite on Linux and macOS for every push and pull request. To release, bump `VERSION` in `src/types.goose`, then push a matching tag (`git tag v0.3.2 && git push origin v0.3.2`). `.github/workflows/release.yml` tests, builds the macOS universal and static Linux x86_64/arm64 archives, and publishes them with `SHA256SUMS` as a GitHub release, which the install one-liner downloads. See `AGENTS.md` for the source layout and Goose notes.

## Contributing

Bug reports and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md), the [Code of Conduct](CODE_OF_CONDUCT.md) and the [changelog](CHANGELOG.md). Questions go to [Discussions](https://github.com/argonloop/jgoose/discussions). Report security issues privately as described in [SECURITY.md](SECURITY.md).

## Credits

jgoose is a rebuild of [jcode](https://github.com/1jehuang/jcode), a Rust coding agent by Jeremy Huang (MIT), whose behavior served as the reference.

## License

MIT, see [LICENSE](LICENSE). Inspired by jcode.
