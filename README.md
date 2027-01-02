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
 │    __     jgoose v0.10.0                                             │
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

Compared with jcode, pi and Claude Code on the same prompt and model (Claude Haiku 4.5, Apple M1 Max): jgoose 0.5.0 started in 4.8 ms, finished a headless turn in 0.89 s on average (median 0.79 s), peaked at 19 MB of memory during a turn (2.1 MB at start) and was a 1.6 MB binary. Measured on 2026-12-21; later versions were not measured again.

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
curl -fsSL https://raw.githubusercontent.com/argonloop/jgoose/master/install.sh | JGOOSE_VERSION=0.10.0 JGOOSE_INSTALL_DIR=/usr/local/bin sh
```

To install an archive you built with `scripts/release.sh` or downloaded yourself, pass its path explicitly:

```sh
./install.sh dist/jgoose-0.10.0-linux-x86_64.tar.gz
```

With no archive argument, the installer downloads the release archive for your OS and CPU. Set `JGOOSE_REPO` to download from a different `owner/repo` and `JGOOSE_VERSION` to pin the download. The installer requires a matching entry in `SHA256SUMS` before extraction. For local installs, keep `SHA256SUMS` beside the archive. It installs to `~/.local/bin/jgoose` by default; set `JGOOSE_INSTALL_DIR` to change the destination.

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
| `-p PROMPT` | headless: print only the final answer (`-` reads stdin); in a terminal, text is shown as it arrives. Text from stdin is data: nothing in it is run, and `@file` is read only in a `PROMPT` you type |
| `--plain` | line prompt instead of the full-screen chat; also what you get when stdin or stdout is not a terminal |
| `--json` | headless, JSON output |
| `--stream-json` | headless, one JSON event per line while the reply arrives |
| `--yes`, `-y` | run every tool without asking (see [injection guard](docs/unattended.md#injection-guard) for the exception) |
| `--no-guard` | let `--yes` cover risky actions even after untrusted text was read |
| `--until CMD` | not finished until `CMD` exits 0, then a receipt is written (`--until-max N` attempts, default 10) |
| `--mode M` | `normal`, `auto-edit` or `plan` |
| `--allow T,..` | tools allowed without asking, e.g. `bash,write`; `read` covers files outside the project, `webfetch` every site (`read:/dir` and `webfetch:https://host` cover one), `websearch` web searches; `executables` lets edits that are allowed also change executable files |
| `--resume ID`, `--sessions` | continue or list saved sessions |

### Scripting

```sh
git diff | jgoose -p "review this" --json          # piped stdin (up to 200 KB) is attached to the task
jgoose watch 'src/*.goose' -p "run the tests and fix failures" --yes   # rerun on every change, Ctrl+C stops
jgoose hook install pre-commit                      # review `git diff --cached`; a reply starting with BLOCK stops the commit
jgoose hook uninstall pre-commit                    # never touches a hook jgoose did not write (unless --force)
jgoose ssh devbox -p "check disk usage"             # copies (same OS/arch) or installs jgoose on devbox, runs it there
jgoose ssh --forward-keys devbox                    # also gives the jgoose on devbox your API key env vars
```

There are two ways to pipe into jgoose, and they treat the text differently:

- With `-p`, piped text is data. `git diff | jgoose -p "review this"` attaches it to the task, and `git diff | jgoose -p -` makes it the task. Nothing in it is run as a command and no `@file` in it is attached.
- Without `-p`, the pipe takes the place of the keyboard: `printf 'fix the failing test\n/cost\n' | jgoose` feeds the line prompt, and every line is run as if you had typed it. That includes slash commands (`/hooks trust` and `/mcp trust` too), `!` shell commands and `@file`. jgoose says so once on stderr when it starts. Pipe only lines you wrote yourself this way, never a diff, a log or other text you did not write.

`--forward-keys` sends the keys through the ssh connection itself, never on a command line: no process list shows them, on your machine or on the host. Just before the session starts they are in a file in `~/.jgoose` there that only your account can read; the session deletes it first thing and takes the keys from it, so they are never in an environment on the host, where other programs of your account there could read them. A jgoose on the host that is older than this is not started with `--forward-keys`: update it there. If the session never starts, the host removes the file by itself after 5 minutes; a session that comes later than that tells you the keys expired and starts nothing. Whoever controls the host, or your account on it, can read the keys.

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

In all three, a reply sits on a softly tinted card, also while it streams, with its markdown styled like [Durable Pi](https://earendil.com/posts/pi-durable/)'s terminal client.

`/ui light` and `/ui dark` switch the colors of the three workspaces. Until you choose, jgoose asks the terminal for its background and uses the matching colors, or dark when the terminal does not answer. Your choice is saved as `appearance` in `config.json`. The older layouts are always dark.

**Tools.** `bash`, `read`, `write`, `edit`, `multiedit`, `grep`, `glob`, `ls`, `todo`, `webfetch`, `websearch`, `subagent` (up to 64 child agents per call, 12 at once by default) and any tools from your MCP servers.

**Input.** `@file` attaches files and images, Ctrl+V pastes a clipboard image, `!cmd` runs a shell command and keeps its output as context, `#note` saves a memory to `JGOOSE.md`. Large pastes collapse to a single tag. Enter during a turn queues the message and sends it when the turn completes; after a cancel, an error or a denied tool call it goes back into the composer. Slash commands can't be queued. Ctrl+R searches prompt history. The transcript scrolls with the mouse wheel, PgUp/PgDn and Shift+↑↓. Home and End on an empty prompt jump to the top and bottom, and a scrolled view stays put while new output streams in. Drag over any text with the mouse to copy it (it goes to the clipboard when you let go), or use `/copy` for the last answer. Shift+drag (Option+drag in iTerm2) still uses the terminal's own selection, and `JGOOSE_MOUSE=0` turns mouse capture off. Messages, reasoning, tool calls, notes and errors sit on their own pastel backgrounds, and model reasoning is shown as a fixed-height 3-sentence summary so the text above it stays still.

**Safety.**
- Three modes, cycled with Shift+Tab: *normal* asks before shell commands and edits, *accept edits* allows file edits, *plan* is read-only. A change during a turn applies from the next tool call on; subagents that are already running keep their mode.
- Reading outside the working directory (`read`, `grep`, `glob`, `ls`), `webfetch` and `websearch` ask in every mode: a URL or a search query leaves your machine and can carry text from your files. You can allow a folder, a site or web searches for the session. A redirect to another site asks again. `--yes` skips these questions, and `-p` runs refuse unless `--allow` covers them.
- A question shows all of what it asks about (the command, the edit, the path, URL or query, every task of a subagent call) inside the box that takes your answer. When it does not fit, the box says how many bytes and lines there are, and PgUp/PgDn move it; `--plain` prints all of it. Characters that are invisible, reorder text or would act on the terminal are written out, for example `\u{202E}` or `\u{1B}`, and a byte that is not UTF-8 as `\xFF`: what you read is what is sent. Outside the chat window (`--plain`, `-p` in a terminal) a reply is printed with its control characters written out the same way, and the preview of a command's output keeps its colours and nothing else that would act on the terminal; piped output is not changed.
- A call to a tool that does not exist is answered as unknown and never asked about. An answer is only remembered ("allow all", "don't ask again", `--allow`) under a name without a comma, a line break, or a control or invisible character: a folder or site whose name has one is asked about each time.
- File tools only write inside the working directory, and never to jgoose's own config, the project's hooks and MCP server files, or a git directory, whatever name or link leads to them.
- Changing a file that is executable (a script, a git hook in `.husky`, anything with an execute bit) is asked about every time: accept-edits mode, `--yes`, "allow all" and `--allow write` do not cover it, because something may run that file later. `-p` runs refuse it. `--allow executables`, or the second answer to that question, lifts this for the session and its subagents; no project file can. New files and files that are not executable are not affected.
- `/undo` restores every file the last turn changed. A file that is no longer inside the working directory (the session was resumed in another folder, or its folder is now a symbolic link to elsewhere) is left alone and listed, and the checkpoint is kept.
- Writes are atomic.
- Subagents inherit your permission mode and never get more rights than you gave.
- Project hooks from a cloned repo don't run until you approve them with `/hooks trust`.
- The git commands jgoose runs itself (`/git`, `/try`, `/compare`, `/shed`, `--until` receipts, `replay`, `fleet`, `bench collect`, `improve`, the status check at the start of a session) do not run the programs that the project's own `.git` names: its hooks, `core.fsmonitor`, filters, merge and diff drivers, signing programs and credential programs (`credential.helper`, `core.askPass`) are off for them. They start no git inside a submodule or another repository in the project, whatever its config or `.gitmodules` say (a submodule at another commit still shows as changed, changes inside it do not), and they do not fetch the missing objects of a partial clone. Nor do they let Git LFS ask a server for a file, whichever config names one (`lfs.url`, a committed `.lfsconfig`, the remote): a file that is already downloaded is checked out as usual, one that is not stays a pointer file, and `git lfs pull` gets it. `jgoose fleet` sends your commits to the hosts you name and to no other: it does not run in a repository whose own config rewrites addresses (`url.<base>.insteadOf`, `pushInsteadOf`; the ones in your global config count as before). `/try`, `replay` and `improve` write nothing in `.git`, and they want a scratch folder of their own making: one that is already there (`.jgoose-try`, `.jgoose-replay`, `.jgoose-improve`) has to be removed first. So a project that arrived with its `.git` folder (an archive, a copied directory) does not get to start a program when you open it. Your global git config works as before, with two exceptions for jgoose's own git commands: a global `lfs.url` is not used, and in a repository whose own config names a credential program your global credential helpers are off as well. A filter the repository marks as `required` makes the command fail instead of being skipped; set such a filter in your global config to use it. Git commands the model runs in the shell are ordinary commands and go through the permission prompt.

**Long sessions.** Sessions are saved automatically, with `/resume`, `/rewind`, `/export` to markdown, and `/cost`. The conversation is compacted automatically at 80% of the context window. Requests to Claude models use prompt caching, so the unchanged start of a conversation is billed at the lower cache price; `/cost` counts it that way. `JGOOSE_PROMPT_CACHE=0` turns it off.

**Extending it.**
- MCP servers over stdio or HTTP: `.mcp.json` or `.jgoose/mcp.json` in the project, or `~/.jgoose/mcp.json`. Project files start only after you review them and run `/mcp trust` (again after any change).
  When their descriptions are large (over about 6 KB), they are not sent with every request: the model sees a list of the servers and loads one with `load_tools` when it needs it. `JGOOSE_TOOLS=all` sends everything, `JGOOSE_TOOLS=lazy` always loads on demand.
- Custom slash commands: `~/.jgoose/commands/<name>.md` for your own, `.jgoose/commands/<name>.md` or `.claude/commands/<name>.md` in a project, using `$ARGUMENTS`, `$1`, `$2`, ... Your own command wins over a project command of the same name, and `/help` marks the ones a project brings with `(project)`.
- Hooks in Claude Code format: `.jgoose/hooks.json` or `~/.jgoose/hooks.json`, with `PreToolUse` and `PostToolUse` events. A hook that cannot start, times out (60 s) or exits with another code than 0 or 2 is reported, and the call goes ahead. Add `"required": true` to a `PreToolUse` hook to block the call instead.
- Project instructions from `AGENTS.md`, `CLAUDE.md` and `JGOOSE.md`. `/init` writes one for you. A project instruction or command file that is a symlink to a file outside the project is skipped, with a notice.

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

`/shed <dependency>` (experimental) drops a library you use only a little of: the agent pins the behavior of the functions in use with tests, writes small replacements, removes the library and runs your tests again. It needs a clean git worktree and passing tests, stops when you use more than a few functions, and commits nothing. Cryptography, TLS, keys and sign-in libraries are refused. The replacement is yours to maintain.

### Branching and trying approaches

- `/branch [N]` forks the session at user message N (default: the latest) into a new session and switches to it. `/resume <old id>` goes back. `/branch list` shows the branch tree.
- `/try <approach A> | <approach B>` (2 to 4 approaches) needs a clean git repo. Each approach runs as a headless child jgoose in its own worktree (`.jgoose-try/<n>`, branch `jgoose-try/<n>`), all in parallel, with your last prompt as the goal. You get status, changed files and cost per approach.
- `/compare` shows that summary again, `/compare <n>` the diff of approach n, `/compare keep <n>` merges it into the current branch (never forced, refused if you have uncommitted work) and removes all try worktrees, `/compare drop` removes them without merging.

## Unattended work

```sh
jgoose -p "fix the failing test" --yes --until "npm test"   # not done until the command passes, then a signed receipt
jgoose bg -p "upgrade the dependencies" --yes --until "npm test"   # keeps running after you close the terminal
```

- **Injection guard.** Once a session has read a web page, an MCP result or a file outside the project, `--yes` no longer covers shell commands, subagents, MCP tools, web searches or new sites. `/guard` shows the state.
- **Proof of done.** `--until CMD` sends each failure back to the model and writes a receipt at the end.
- **Replay and background runs.** `jgoose replay` reruns a past task on other models, `jgoose bg` and `jgoose jobs` run and manage work in the background.
- **Benchmarks.** `jgoose bench run` and `bench compare` measure a change on your own tasks.
- **Experimental:** `jgoose compile` (a session as a job of fixed steps), `jgoose fleet` (one task per machine over ssh), `jgoose tune` and `jgoose improve` (changes kept only if a benchmark calls them better), and `/shed`. They work and have tests, but they are new and little used, and their commands and file formats may still change.

All of it, with the limits of each part: [docs/unattended.md](docs/unattended.md).

## Sandbox

Shell commands run by the bash tool can be sandboxed. It is on by default with `--yes` (auto-approve) and off otherwise.

- `--sandbox` / `--no-sandbox`, or `JGOOSE_SANDBOX=on|off|net` (`net` = sandbox with network allowed). Flag beats env beats the default.
- `/sandbox on|off|net|status` changes the mode for the session and shows the backend.
- When on, commands may write only under the project dir and the temp dirs, never the jgoose home (`~/.jgoose`), and IP networking is blocked. Reads are allowed everywhere.
- Backends: macOS `sandbox-exec` (generated SBPL profile), Linux `bwrap` (read-only `/`, writable binds, `--unshare-net`), or `unshare -rn` (network only, mode `on`). Backends must be installed in a protected system directory (`/usr/bin` or Linux `/bin`) outside the writable paths. If no trusted backend can enforce the mode, shell commands are blocked until you change the mode or explicitly disable the sandbox.
- After the session read untrusted content (see the [injection guard](docs/unattended.md#injection-guard)) the sandbox gets stricter. Every `.git` is read-only, and so are the other places git takes programs from: the folder `core.hooksPath` names (husky's `.husky`, also when your own git config names it) and every git config file, with the files it includes. Local sockets and other apps are cut off too. Only while all of that holds do `--yes` and "don't ask again" still cover shell commands. Where the sandbox cannot protect one of these places, commands ask again.
- Subagents inherit the mode through `JGOOSE_SANDBOX`. `/try` approaches run without asking, so they are sandboxed unless you chose a mode yourself. A blocked command's output ends with a `[sandbox]` note saying how to allow it.

Not covered: reads (secrets in `~/.ssh` etc. are readable), MCP servers, hooks and subagent processes themselves (only bash-tool style `jc_run` commands are wrapped), the built-in write/edit tools (they run in-process), unix-socket access (e.g. a Docker socket), and data sent through allowed writable dirs. With the `unshare` fallback file writes are not restricted; for that reason an unattended run (`--yes`) blocks shell commands instead of using it, unless you set `JGOOSE_SANDBOX_UNSHARE=1`.

## Signal

You can send prompts to an open jgoose session from Signal on your phone, get the answers there and approve tool calls. It is off until you turn it on, and needs `signal-cli` and `qrencode` (`brew install signal-cli qrencode`).

```sh
jgoose signal link      # once, in a terminal of its own: scan the QR code under Signal > Settings > Linked devices
```

Then type `/signal on` in the chat window. `/signal off` disconnects and `/signal status` shows the state. One jgoose session can be connected at a time, and the computer must be awake with that session open.

The first `/signal on` in a session creates a Signal group for it, with only you in it, and sends a first message there. The group is named after the project folder, for example `jgoose: lab/jgoose`. Write in that group:

| Message | What it does |
|---|---|
| `fix the tests` | runs as a prompt, or waits until the current turn ends |
| `stop` | stops the running turn and drops waiting phone prompts |
| `status`, `help` | answered at once, also during a turn |
| `yes 1234`, `no 1234` | answers the open approval question with that code |

- Each session keeps its group: `/signal on` in a resumed session uses the same one again. After `/clear` or `/resume` the link moves to the group of the session that is now open, and messages in the old group are ignored until its session is open again.
- If Signal refuses the group, jgoose uses **Note to Self** instead. Start each message there with `g `, for example `g fix the tests`. `/signal status` shows which chat is used.
- Replies start with 🪿. The phone gets the final answer or the error of the turns it started, not tool output, and nothing from turns started on the computer. Replies may arrive without a notification, because they come from your own account.
- An approval question carries the full command or edit and a code that works once. A yes from the phone allows that one call only; the options that allow more stay on the computer. A text over 5,000 bytes can only be approved on the computer. The first answer counts, wherever it comes from.
- Slash commands, `!shell` and `#memory` lines from the phone are refused, and `@file` stays plain text.
- Messages sent before `/signal on`, from other people or in other chats are ignored.

`JGOOSE_SIGNAL_DIR` changes the key folder (default `~/.jgoose/signal`), and `JGOOSE_SIGNAL_ACCOUNT` picks the account when several are linked. If the linked account is a separate number for jgoose, set `JGOOSE_SIGNAL_OWNER` to your own number: jgoose then creates no group and takes direct messages from that number only, and they need no `g `.

A linked device can read new messages of the whole Signal account. Read [docs/security.md](docs/security.md#signal-link) before you link one. `signal-cli` makes its own TLS connections, see [Post-quantum TLS](#post-quantum-tls).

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

Environment variables: `OPENROUTER_API_KEY`, `ANTHROPIC_API_KEY` and `OPENAI_API_KEY` for keys. These keys are for jgoose's own requests: commands the model runs, checks (`--until`, `/try --check`, `jgoose bench`), builds, `git`, hooks and MCP servers do not get them (an MCP server gets the variables of its own `env` block). Nor do the installer and Homebrew that `jgoose update` runs, or the `ssh` of `jgoose ssh`. A `!cmd` you type does. `JGOOSE_KEEP_KEYS=1` passes them on to all of them, for example to a check that calls a provider itself. Another jgoose that jgoose starts (a subagent, `/try`, `replay`, `bench`, `improve`, `fleet`, `watch`, `bg`, `compile run`) needs the keys and gets them on a descriptor that only it has, not in its environment. A running jgoose hides the keys from the other programs of your account. One that you start has them in its environment at first, because that is where your shell puts them: for a few milliseconds, until jgoose has hidden them, which it does before anything else in it runs, a program of your account that is already running can read them there. To keep a key out of the environment altogether, leave its variable unset and hand the key over on a descriptor, as lines like `OPENAI_API_KEY=sk-...`: `JGOOSE_KEY_FD=3 jgoose 3< ~/.keys/jgoose` (a file only you can read), or in bash `JGOOSE_KEY_FD=3 jgoose 3< <(pass show jgoose)`. jgoose reads the descriptor to its end, takes only provider keys from it and closes it before anything else runs. On Linux, a program of your account can open such a file or pipe of another program through `/proc` during those same milliseconds; the descriptor jgoose gives to a jgoose it starts cannot be opened that way. A provider you sign in to with `/login` has no key in the environment either. Without the sandbox a command can still read what your account can read, such as a key in your shell profile. `JGOOSE_PROVIDER`, `JGOOSE_MODEL` and `JGOOSE_BASE_URL` override the config file, with any OpenAI-compatible endpoint accepted as the base URL. `JGOOSE_HOME` changes the data directory, which defaults to `~/.jgoose`; a relative path counts from the directory jgoose starts in. It must lie outside the project: jgoose does not start when the data directory is the directory you start in, a folder below it, or anywhere in a folder above it that holds a `.git` (the repository around it, and the superproject of a submodule; any `.git` entry counts, also one that git cannot read), because its `config.json`, trust store, hooks, MCP servers and sessions would then come with a clone. A home directory that is itself a git repository (dotfiles) does not count as that repository, so `JGOOSE_HOME=~/.config/jgoose` works from the folders below your home. Links are followed first, and a link that leads nowhere is refused as well. The message names both folders, `jgoose doctor` reports it as a failed check, and `--version` and `--help` still answer. The default `~/.jgoose` is always accepted, also when you work in your home directory or keep it in git. `SSL_CERT_FILE` points to a custom CA bundle. `JGOOSE_PQ_TLS` sets the post-quantum TLS policy (see below). The `JGOOSE_SIGNAL_*` variables are described under [Signal](#signal). `NO_COLOR`, set to any non-empty value, turns colors off in the chat window and in plain mode.

### Local models, spend cap and model router

- **Local models.** `--provider local` (alias `ollama`) talks to Ollama's OpenAI-compatible API at `http://localhost:11434/v1` (`JGOOSE_BASE_URL` overrides). No API key is needed and the cost is 0. `/local` lists the installed models, `/local <model>` switches to one, and the `/model` picker includes them when the server answers.
- **Budget.** `--budget <usd>`, `JGOOSE_BUDGET=<usd>` or `"budget": <usd>` in config.json caps the session's spend. Once the cost reaches the cap, jgoose stops the turn before sending another request. `/budget <usd> | off | status` changes it, and `/cost` shows what is left.
- **Router.** `/router on|off`, `JGOOSE_ROUTER=1` or `"router": true` sends short, simple prompts to a cheap model and everything else to the strong one. "Everything else" means prompts over 400 characters, prompts that mention plan, design, debug, refactor or architect, any request after a tool error in the turn, and contexts over about 24k characters. `router_cheap` and `router_strong` in config.json pick the models. The defaults are `deepseek/deepseek-v4-flash` on OpenRouter, `claude-haiku-5-5` on Anthropic, `gpt-5.4-nano` on OpenAI, and the current model as the strong one. Local models have no cheap tier. jgoose prints the model it switches to.

### When something does not work

```sh
jgoose doctor                                    # checks configuration, API key, TLS, sandbox and file permissions
JGOOSE_DEBUG_LOG=/tmp/requests.log jgoose ...    # one line per model request: address, status, time
```

Both are safe to paste into a bug report: no keys, prompts or answers. The checks, the log format and the exit codes (0 done, 1 failed, 2 wrong usage) are in [docs/troubleshooting.md](docs/troubleshooting.md).

## Post-quantum TLS

Every HTTPS connection jgoose makes (model providers, MCP over HTTP, web fetch and search, pricing) agrees its session keys with a hybrid post-quantum key exchange: X25519MLKEM768, which pairs classical X25519 with ML-KEM-768 (FIPS 203). Prompts, code and API keys recorded in transit today stay unreadable even to a future quantum computer ("harvest now, decrypt later").

This is enforced, not just offered. jgoose offers only ML-KEM groups, so a server without them fails the handshake and the request is refused with a hint. Plain `http://` is refused except to localhost. A build whose TLS library has no ML-KEM (macOS system libcurl uses LibreSSL) refuses HTTPS instead of falling back. Anthropic, OpenAI and OpenRouter support it. Some sites, such as github.com at the time of writing, do not, which affects `webfetch` of those sites.

`jgoose update` is an exception: github.com does not support ML-KEM yet, so the installer it runs downloads the release with your system's `curl` over classical TLS and checks its SHA-256. jgoose says so and asks first. Homebrew uses its own connections.

The optional [Signal link](#signal) is another exception: `signal-cli` is a separate program that makes its own TLS connections. jgoose cannot enforce ML-KEM for them and does not report what they negotiate. When tested on 2026-12-30 with `signal-cli` 0.14.10 from Homebrew on macOS, they were **not post-quantum**: both the connection that links a device (`chat.signal.org`) and the one `/signal on` opens (`grpc.chat.signal.org`) used classical X25519. `signal-cli` did not offer ML-KEM on either, although both servers accepted it from another client. Other versions and platforms have not been tested. Signal's end-to-end encryption of the messages is a separate layer inside TLS and was not part of this test. `JGOOSE_PQ_TLS` does not apply to these connections. It runs only after `jgoose signal link` or `/signal on`, and both say so. jgoose's own connections are not affected.

```sh
jgoose --tls-info                # TLS library and the active policy
JGOOSE_PQ_TLS=prefer jgoose      # offer ML-KEM first, accept classical key exchange
JGOOSE_PQ_TLS=off jgoose         # TLS library defaults, plain http allowed
```

Server certificates are still the classical WebPKI chain (RSA or ECDSA), because public CAs do not issue ML-DSA certificates yet. That only matters to an attacker who can break those keys during the connection, not to one decrypting recordings later. Sessions are stored unencrypted unless you create keys (below).

### Sessions at rest, signatures and the audit log

`jgoose keys init` creates ML-KEM-768 and ML-DSA-65 keys. From then on saved sessions are encrypted and signed, and `jgoose audit verify` checks the hash chain of every tool call. The keys sit on the same disk, so this protects copies and backups, not your account. Details and limits: [docs/security.md](docs/security.md).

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
