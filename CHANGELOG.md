# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.11.0] - 2027-01-02

Security release: everyone on 0.10.0 or older should update. Check these first if you run jgoose from scripts:

- `-p` runs refuse a web search unless `--yes` or `--allow websearch` is given.
- Changing an executable file asks every time, also with `--yes`, and `-p` runs refuse it unless `--allow executables` is given.
- jgoose does not start when `JGOOSE_HOME` lies inside the project, and project hooks you trusted before need `/hooks trust` once more.

### Changed
- The git commands jgoose runs itself no longer let Git LFS ask a server for a file. An LFS file that is already downloaded is checked out as usual; one that is not stays a pointer file, and `git lfs pull` gets it. This covers `/try`, `/compare keep`, `replay`, `improve`, `bench collect` and the hosts of `jgoose fleet`, and a global `lfs.url` is not used by them either.
- An approval question holds all of what it asks about inside its box: a path, URL or search query of any length or with line breaks, and every task of a subagent call. The box says how many bytes and lines there are when they do not fit; PgUp/PgDn move it.
- In an approval box a run of blank lines takes one row that says how many there are (`··· 200 blank lines ···`), so a query or command that begins with many line breaks still shows what it asks about. The tool row and the line kept after the answer leave leading blanks out.
- Questions show invisible, text-reordering and control characters as escapes such as `\u{202E}` or `\u{1B}`, and bytes that are not UTF-8 as `\xFF`. Outside the chat window (`--plain`, `-p` in a terminal) a reply is printed the same way, and the preview of a command's output keeps its colours and nothing else that would act on the terminal. Piped output is unchanged.
- A folder or site whose name has a control or invisible character is asked about each time: the "don't ask again" answer is not offered for it.
- After untrusted content was read, `--yes` keeps covering sandboxed shell commands only where the sandbox can protect every place git takes programs from. Where it cannot (for example a hooks folder behind a link, or on Linux one that does not exist yet), commands ask again, `/try --check` asks before a check, and `jgoose bench` counts the run as not judged.
- `JGOOSE_KEY_FD=<number>`: jgoose takes provider keys from an open descriptor (`NAME=value` lines), so they need not be in its environment: `JGOOSE_KEY_FD=3 jgoose 3< keyfile`.
- `JGOOSE_KEEP_KEYS=1` no longer puts the keys in the environment of a jgoose that jgoose starts. A key whose value has a line break is not passed to such a jgoose.
- `jgoose ssh --forward-keys` and `jgoose fleet --forward-keys` do not start a host's jgoose that is older than this release, and say so.
- Your own `~/.jgoose/commands/<name>.md` now wins over a project command of the same name. `/help` and the command menu mark the commands a project brings with `(project)`.
- `/undo` in a session resumed from another folder no longer restores files of the first project: they are listed and the checkpoint is kept.
- `write` and `edit` on a symbolic link to a file inside the project now change that file and keep the link. Before, the link was replaced by a regular file.
- A filter the repository marks `required`, a merge driver or a signing program set in the project's own `.git/config` makes jgoose's git command fail with an explanation instead of running. Set it in your global git config to use it. jgoose runs no git command in a repository whose own config has `includeIf`, and says so.
- `/git` and the clean-worktree checks of `/try`, `/compare keep`, `/shed` and `jgoose fleet` no longer report uncommitted changes inside submodules.
- `/try` and `jgoose replay` commit a run that read untrusted content when the only filter is in the repository's own config, because it is not run. They still refuse when a filter of your own config is not plain git-lfs.
- `/hooks trust` and `/mcp trust` refuse a file that is not a JSON configuration and say why.
- A relative `JGOOSE_HOME` counts from the directory jgoose starts in, also for the jgoose that `/try`, `jgoose replay` and `jgoose improve` start in a worktree. Before, they used a folder inside the project.
- `jgoose ssh --forward-keys` makes one more ssh connection before the session, and one after a session that ends with an error. If the session did not start, it removes the key file from the host and says so. A session that starts more than 5 minutes after the keys were sent says that they expired and starts nothing: run the command again. A key whose value contains a line break is left out, with a message.
- `jgoose fleet --split`: a host on another platform whose own jgoose is older fails a planned task with `unknown flag: --stdin-typed` until jgoose is updated there.
- `jgoose replay`, `jgoose bench`, `jgoose improve` and the agent fallback of `jgoose run` no longer scan their task text for `@file`.
- A receipt says `files_known: false` when git could not list the changed files.
- jgoose's own git commands no longer fetch the missing objects of a partial clone: a command that needs an object you do not have fails instead of fetching it. jgoose runs no git command in a repository whose own config declares a partial clone and also names a program to fetch with (`remote.<name>.uploadpack`, `core.gitProxy`), and says so.
- `/compare <n>` always shows a changed submodule as its two commit ids.
- `/try`, `jgoose replay` and `jgoose improve` refuse to start when their scratch folder (`.jgoose-try`, `.jgoose-replay`, `.jgoose-improve`) is already there, and say how to remove it. They no longer write to `.git/info/exclude`: the scratch folder hides itself with its own `.gitignore`.
- `jgoose fleet` does not run in a repository whose own git config rewrites addresses (`url.<base>.insteadOf`, `pushInsteadOf`), and says so. Rules in your global git config work as before.
- Changing a file that is executable (a script, a git hook) is asked about every time: accept-edits mode, `--yes`, "allow all" and `--allow write` no longer cover it, and `-p` runs refuse it. `--allow executables`, or the new answer to that question, lifts this for the session and its subagents.
- When the line prompt reads from a pipe or file instead of a terminal, jgoose says once on stderr that every line is run as if typed (slash commands, `!` shell commands, `@file`) and that `-p` is the way to pass piped text as data. `--help` and the README tell the two forms apart.
- `websearch` asks before every search, in every mode, and shows the whole query: the query leaves your machine and the model writes it. `--yes` skips the question, `-p` runs refuse unless `--yes` or `--allow websearch` is given, and the session answer and `--allow websearch` reach subagents.
- `grep` and `glob` over a project take about a third less time per call.
- File tools no longer write the project's MCP server files (`.mcp.json`, `.jgoose/mcp.json`): edit them yourself, then run `/mcp trust`. In a linked git worktree they also refuse the worktree's git directory and the shared one when those lie inside the project.
- An outside read that you approve covers that one path for that one call. If the path leads elsewhere by the time the tool runs, the call is refused, also under `--yes` or `--allow read`.

### Security
- jgoose's own git commands no longer run a `credential.helper`, `credential.<url>.helper` or `core.askPass` set in the project's own `.git/config`, and no config (`lfs.url`, a committed `.lfsconfig`, the remote) can send Git LFS to a server during them. Before, a project that arrived with its `.git` folder could run a program through `/try`, `replay`, `improve` or `bench collect` when Git LFS was installed. In such a repository the credential helpers of your global config are not used by jgoose's git either.
- After untrusted content was read, sandboxed commands can no longer write the folder `core.hooksPath` names (for example husky's `.husky`) or a git config file inside the project, and run without a question only where the sandbox protects them. `/try --check` and `jgoose bench` use the same rule for their checks.
- A call to a tool that does not exist is answered as unknown without a question, and is recorded in the audit log. A grant with a comma, a line break, a control or invisible character, or blanks at its ends is never remembered; `--allow` names such a value and ignores it. Before, a made-up tool name could carry a second grant into the session's "allow all" answer.
- A jgoose that jgoose starts (subagents, `/try`, `replay`, `bench`, `improve`, `fleet`, `watch`, `bg`, `compile run`) no longer has your provider API keys in its environment, where other programs of your account could read them for a moment at its start. It gets them on a descriptor only it has, also on a host with `--forward-keys`. jgoose hides the keys of its own environment earlier, before anything else in it runs.
- The git commands jgoose runs itself (`/git`, `/try`, `/compare`, `/shed`, `--until`, `jgoose replay`, `jgoose fleet`, `jgoose bench collect`, `jgoose improve`, the status check at session start) no longer run programs named by the project's own `.git`: hooks, `core.fsmonitor`, filters, merge and diff drivers, signing programs. A project that arrives with its `.git` folder, as an archive or a copied folder, can no longer start a program when you open it. Your global git config works as before.
- jgoose's own git commands no longer start git inside a submodule or another repository in the project, whatever the project's `.git/config` or `.gitmodules` say (`submodule.<name>.ignore`, `submodule.recurse`, `diff.submodule`, `fetch.recurseSubmodules`, `push.recurseSubmodules`). Before, a nested repository's own config could run a program on the first turn. `/try`, `jgoose replay`, `jgoose improve`, `jgoose bench` and the fleet hosts stage changes without `git add -A`, which looked inside checked-out submodules. A partial clone's transport programs are not run either.
- `/compare keep` no longer fetches a missing `.gitmodules` in a repository that says it is a partial clone, which ran the repository's own `core.sshCommand`. No git command jgoose runs fetches a missing object.
- `jgoose fleet` sends commits to the hosts you name or nowhere: a `url.<base>.insteadOf` of the project's own git config can no longer redirect its push and fetch.
- `/try`, `jgoose replay` and `jgoose improve` no longer write through links a project ships: at `.git/info/exclude`, at their scratch folder, or inside it. `jgoose hook install` refuses a symbolic link at the hook's place, and the hook it installs runs no diff program from the repository's config.
- A file tool can no longer silently replace a program that your next git command runs: an existing executable file, such as a git hook wherever git finds it, is never changed by an auto-approved call. File tools also refuse every file of a bare repository used as the working directory, and any git directory inside the project.
- `--until` no longer runs text from `.git/HEAD`, a ref file or `packed-refs` as a shell command.
- `jgoose fleet` no longer lets the repository's config turn a host address into a command (`ext::`), and pushes with `--no-verify`.
- `write`, `edit` and `multiedit` write the file that was checked. A folder swapped for a symbolic link between the check and the write is no longer followed: the call is refused.
- `edit` and `multiedit` no longer read a file they may not write. A target outside the working directory gets the same refusal whatever it contains. Before, the answer told whether `old_string` occurred in it.
- `/undo` checks every path again before it restores or deletes a file. A file that is no longer inside the working directory, or whose folder became a symbolic link to elsewhere, is left alone and listed.
- jgoose no longer starts when its data directory (`JGOOSE_HOME`) lies inside the project: the directory you start in, a folder below it, or at or below any folder above it that holds a `.git` entry of any kind (so also a submodule's superproject, and a tree whose `.git` cannot be read), links followed. Its `config.json`, trust store, hooks, MCP servers and sessions would come with a clone. It exits with code 2 and names both folders, `jgoose doctor` shows it as a failed check, and `--version` and `--help` still answer. The default `~/.jgoose` is not affected, and a home directory that is itself a git repository does not count as the project. A `JGOOSE_HOME` that is a link leading nowhere is refused as well.
- `/hooks trust` and `/mcp trust` are recorded separately, so trusting a hooks file can no longer trust an MCP configuration. Project hooks trusted with an older version need `/hooks trust` once more.
- `jgoose update` no longer passes your provider API keys to the installer or to Homebrew. The same holds for the `ssh` that `jgoose ssh` starts, `jgoose signal link`, the Claude sign-in and the program checks of `jgoose doctor`. `JGOOSE_KEEP_KEYS=1` passes them on as before.
- A project `AGENTS.md`, `CLAUDE.md`, `JGOOSE.md` or custom command file that is a symbolic link to a file outside the project is no longer read. jgoose says once that it skipped it. The file is read at the exact location that was checked, so swapping it for such a link at that moment loads nothing either.
- `read`, `grep`, `glob` and `ls` read the path that the permission check judged. A link or folder of the project that points outside by the time the tool runs is refused instead of read.
- `#note` no longer writes through a `JGOOSE.md` symbolic link that leaves the working directory: it is refused with the message of the file tools. A `JGOOSE.md` linked to a file inside the project still takes the note.
- File tools refuse the project's hooks file and the repository's git directory as files, whatever name leads to them. A `.jgoose` or `.git` that is a link to an ordinary folder, a `.git` file that names one, and another letter case no longer get a write through.
- `@path` mentions in text piped into `jgoose -p`, or in a prompt read from stdin (`jgoose -p -`, `jgoose bg -p -`), no longer attach files. Only the task you type is scanned for `@file`, which includes a `/try` approach and the task after `jgoose bg -p`.
- `jgoose ssh --forward-keys` no longer puts your API keys on a command line, where the process list of your machine and of the host showed them for the whole session. They go through the ssh connection into a file on the host that only your account can read, and the session deletes it before it starts. If no session takes it, the host removes it by itself after 5 minutes.
- An `@path` in a task the model writes for a subagent, or that the planner of `jgoose fleet --split` writes for a host, no longer attaches that file. Before, such a task read any file named this way without the question that `read` asks outside the project. A task you type after `jgoose fleet --task` still attaches.

## [0.10.0] - 2026-12-30

### Added
- Use an open jgoose session from Signal on your phone. `jgoose signal link` links this computer to your Signal account once, and `/signal on` creates a Signal group for the session, with only you in it. Prompts you write there run in the session, the final answer comes back, and approval questions can be answered with a code that works once. If Signal refuses the group, Note to Self is used instead. It is off by default and needs `signal-cli` and `qrencode`. `signal-cli` makes its own TLS connections, for which jgoose cannot enforce post-quantum key exchange; version 0.14.10 from Homebrew on macOS used classical X25519 when tested on 2026-12-30. Read [docs/security.md](docs/security.md#signal-link) before you link an account.
- `jgoose doctor` checks the optional Signal link: whether `signal-cli` is installed and only you can open the key folder.

### Changed
- Answers and thinking appear in the chat window at an even pace instead of jumping with every network chunk.
- User messages, answers, thinking, tool calls, tool output, info and errors each have their own faint background, in the dark and the light theme. Dark terminals with 256 colors show some of them in the same grey.

## [0.9.0] - 2026-12-29

### Added
- `/login` without an argument lists the sign-in providers (Claude subscription, Azure, custom OAuth) and continues straight into the one you pick. `/login <provider>` works as before.

### Changed
- Each workspace has a new, wider loader on the status line while a turn runs: a spreading pulse in Focus, a rolling wave in Minimal and a twisting helix in Swarm. `/ui` previews them. The animations come from [rattles](https://github.com/vyfor/rattles). Agent and tool rows keep their one-column spinners.

### Security
- Checks and builds no longer get your provider API keys: the `--until` and `/until` check, `/try --check`, the checks of `jgoose bench` and the build of `jgoose improve` all run code the model may have written. The same goes for the `git` commands jgoose runs, which can start filter programs set up in the repository, also on the hosts of `jgoose fleet --forward-keys`. If a check needs a key, `JGOOSE_KEEP_KEYS=1` passes the keys on as before.
- A command that runs without the sandbox can no longer read the keys from the environment of jgoose, or of a shell between jgoose and a subagent or background run. On Linux, other programs of your account cannot read its memory either, so jgoose leaves no core dump and a debugger cannot attach to it without root.

## [0.8.0] - 2026-12-27

### Changed
- In the three workspaces a reply now sits on a softly tinted card with padding, while it streams and after. Its markdown is styled like Durable Pi's terminal client: pink headings and list marks, amber inline code, plain fences around code and a thin bar beside quotes. `/ui light` has its own colors. The older layouts look as before.

### Fixed
- Tests: settings of the calling shell no longer reach the tests. `autonomy_test` could write to your real git config when `XDG_CONFIG_HOME` was set, suites failed when run from inside jgoose, and `cli_scripting_test` failed with a global `core.hooksPath`. Sandbox checks that need a folder outside the temp folders are skipped, with the reason, when there is none.

## [0.7.0] - 2026-12-24

### Added
- The `claude` provider shows the reply as it arrives, in the chat window and in headless mode.
- `jgoose -p` shows the reply as it arrives when stdout is a terminal. Pipes and `--json` still get only the final answer. New `--stream-json` prints one JSON event per line.
- `jgoose update` updates jgoose the way it was installed, with Homebrew or `install.sh`. The README explains how to update older versions.

### Fixed
- `/undo` keeps the checkpoint when a file could not be restored, so the only copy of the original is not lost. A second `/undo` tries again.
- `--budget` covers subagents: their cost is added to the run, each one gets a share of what is left, and none is started once the budget is spent.
- A reply whose stream closes before its end marker (`finish_reason`, `[DONE]` or `message_stop`) is no longer taken as complete. It is asked for again, and after four tries it is an error. Tool calls from such a reply are not run, and `--stream-json` sends `retry`.
- In headless mode an empty reply is an error (`is_error: true`, exit code 1) instead of an empty answer.
- The session is saved after every step in the chat window and in `--plain` mode too, so a crash or a kill no longer loses the whole turn.
- A session that cannot be saved is reported in the chat, and `--json` has a new `session_saved` field. `/save` no longer says "saved" when the write failed.
- Provider API keys no longer reach the commands the model runs, hooks or MCP servers. `JGOOSE_KEEP_KEYS=1` passes them on as before.
- A hook that cannot start, times out or exits with a code other than 0 or 2 is now reported instead of being ignored. A `PreToolUse` hook marked `"required": true` blocks the call when it fails. A hook that does not read its input can no longer hold a call past the 60 s timeout.
- An overload or rate-limit error that arrives inside a reply stream is retried like an HTTP 429 or 5xx. Retries wait at least as long as `Retry-After` asks (up to a minute), with a little jitter.
- The output of a bash command is kept small while it is read (the first and last 15 KB), so a command that prints hundreds of megabytes no longer uses that much memory. The result now shows the end of the output as well as the start.
- `read` now says how many lines the file has and where to read on when it did not show all of it. `grep` says when a file was larger than 4 MB and only its start was searched.
- With OpenAI-compatible providers, stored tool arguments that are not valid JSON are sent as `{}`, as with Anthropic, so one cut-off tool call no longer breaks every later request of the session.
- Tool results are made valid UTF-8 before they are stored: a command that prints binary bytes no longer makes the provider refuse the request.
- Commands, hooks and MCP servers no longer inherit an ignored SIGPIPE, so pipelines like `yes | head` end quietly again.
- A stdio MCP server that exited is started again on the next call to one of its tools (up to 3 times), instead of failing every call for the rest of the session. A call the server died in is reported as an error and not sent twice.
- New `context_window` setting (config.json, or `JGOOSE_CONTEXT_WINDOW`) gives the context size of a model jgoose cannot look up, such as a local one, so its conversation is compacted at 80% like any other. When a provider answers that the context is full, jgoose now compacts the conversation and repeats the request once instead of ending the turn.
- With `--yes` and no `bwrap`, jgoose no longer falls back to `unshare -rn`, which cuts the network but leaves file writes unrestricted. Shell commands are blocked instead, unless `JGOOSE_SANDBOX_UNSHARE=1` accepts the weaker sandbox.
- A session can be open in one jgoose at a time. Resuming a session that another jgoose has open is refused, so two runs no longer overwrite each other's saves. The lock is taken before the session is read, a lock file that cannot be opened is reported instead of being taken as free, and a `/branch` that fails keeps the lock of the session it started from.
- `--budget`: a try that failed after the provider reported its cost is counted, no retry or fallback is sent once the budget is spent, a subagent that waits for its turn is not started once the others spent the budget, and the cost of subagents stopped with Esc is kept.
- A retry no longer waits for the `Retry-After` of an earlier response.
- The debug log shows only well-known parts of the endpoint path, so a token in a gateway URL is not written to it.
- `jgoose doctor` says "sessions are saved encrypted" only when the key pair exists, and reports a home or sessions entry that is not a folder as a failure.
- When a child's environment without the API keys cannot be built, the command is not started, instead of getting the keys.
- Session files now carry a format number (`{"format":2,"messages":[...]}`). Older files, a bare array, still load; a file from a newer jgoose is refused with a clear message instead of being half-read.
- The provider is told from the host of the base URL, not from the name appearing anywhere in it, so `https://openrouter.ai.example.com` or a path containing `api.openai.com` is no longer treated as OpenRouter or OpenAI (#34).
- `/model`, `/fallback`, `/effort`, `/thinking` and `/ui` now write `config.json` through one writer that keeps every key it does not know, such as `context_window`. Before, `/model` and `/fallback` dropped them. A `config.json` that is not valid JSON is left alone instead of being overwritten.
- Tests: `scripts/test.sh` reports a suite with skipped checks as `skip` instead of `ok`, and fails on it when `CI` is set unless `ALLOW_SKIP` names the skip.
- Release: the tests run on the tag that is released (a manual republish tested the wrong commit), the Linux arm64 binary is started once before it is published, every GitHub Action is pinned to a commit id, and each binary comes with an SBOM (`*.sbom.json`).
- Docs: the README speed figures now match `bench/results.json` and name the measured build (0.5.0: 0.89 s per turn, 19 MB, 1.6 MB binary; the old text said 0.83 s, 9.5 MB and 0.9 MB). The long reference parts moved to `docs/unattended.md` and `docs/security.md`, and `compile`, `fleet`, `tune`, `improve` and `/shed` are marked experimental.
- Tests: `scripts/sanitize.sh` runs the suite with jgoose and the native code built under AddressSanitizer and UndefinedBehaviorSanitizer, and `tests/fuzz_parsers_test.goose` feeds broken input to the stream, MCP, session and terminal parsers. CI runs the unit suites and the fuzz test this way.
- Local models: jgoose no longer downloads the OpenRouter model list when the provider is local, so the first start is faster and no request leaves the machine.
- Help: `--help` and `/help` mark `tune`, `compile`, `fleet`, `improve` and `/shed` as experimental, and `--help` now lists `improve`.
- New `jgoose doctor`: checks configuration, API key, TLS, sandbox, the home folder and who can read your keys, and exits 1 when something is wrong. `JGOOSE_DEBUG_LOG=<file>` logs one line per model request (address, status, time). Neither shows keys, prompts or answers. Exit codes are documented in `docs/troubleshooting.md`.
- A subagent that was stopped by its share of `--budget` is now counted at what it really spent, not at the smaller share.

## [0.6.0] - 2026-12-23

**New and lightly tested:** `jgoose compile`, `jgoose tune`, `/shed` and loading MCP tools on demand pass the offline tests, but have not been used much with real models yet. `JGOOSE_TOOLS=all` turns loading on demand off.

### Added
- Large MCP servers load on demand: when their tool descriptions pass about 6 KB, the model sees a list of the servers and loads one with `load_tools`. `JGOOSE_TOOLS=all` sends everything, as before.
- Prompt caching for Claude models, on the Anthropic API and OpenRouter. `/cost` and `--budget` price cached tokens separately. `JGOOSE_PROMPT_CACHE=0` turns it off.
- `jgoose compile <session>`: turns a session that worked into a job of fixed steps, saved only if it makes the session's files again. When a run fails its check, nothing is written and the agent does the work.
- `jgoose tune`: tries other prompt wordings on this project's past sessions and keeps one only when the benchmark says it is better. `jgoose tune off` removes it.
- `/shed <dependency>`: replaces a library you use only a little of with your own code, checked by your tests. Cryptography, TLS, keys and sign-in libraries are refused.
- `/review`, `/commit`, `/commit-push` and `/fix` take extra text. `/tui` and `/themes` open `/ui`, and `/models` opens `/model`.
- The footer of Minimal and Swarm mentions `Ctrl+O`, which shows or hides tool output.
- `jgoose bench run|compare|collect` and `jgoose improve`: a benchmark of tasks with checks, a verdict between two runs, failed sessions turned into new tasks, and one proposed change to jgoose kept on a branch only when the benchmark says it helped. Five starter tasks in `bench/tasks`.
- `/ui`: three chat workspaces, `focus` (the default for new users), `minimal` and `swarm`, with a live preview. The choice is saved in `config.json` as `tui`. The older layouts still load from an existing `config.json` until you choose a workspace.
- OAuth sign-in: `/login claude` uses your Claude subscription through the installed Claude Code CLI, `/login azure` and `/login oauth` use the device flow with tokens in the macOS Keychain. `/logout`, and `/auth` shows the status. The Claude CLI ignores the project's `.claude` settings and does not expand `@path` text into files. See `docs/oauth.md`.
- Tool rows show how long the tool took, in every layout but `classic`.
- Enter during a turn queues the message and sends it when the turn completes. After a cancel, an error, an empty reply or a denied tool call the text goes back into the composer.
- `/ui light` and `/ui dark` switch the colors of the three workspaces. The choice is saved in `config.json` as `appearance`. Without one, jgoose asks the terminal for its background and picks the matching colors, or dark when it gets no answer.
- Focus and Swarm show a short start block until the first message.
- `/effort low|medium|high|off` sets how hard the model thinks, for models on OpenRouter and OpenAI. Other providers, the Anthropic API included, do not get it, and `/effort` says so. The choice is saved in `config.json` as `effort`; without it the model's own default applies.
- The model is told to keep a task list for work with 3 or more steps, and is reminded once after 5 tool calls in a turn without one.

### Changed
- Approval boxes show the whole command, or the lines an edit removes and adds, and scroll with PgUp/PgDn or the mouse wheel when it does not fit. The choices state their scope ("allow ALL bash commands this session"). In the chat window, the title of a shell command names the folder it runs in.
- Enter on a partial name of a command that changes the conversation, files, git or sign-in only completes it; a second Enter runs it. `/c` + Enter no longer clears the conversation.
- `/help` groups the commands. The slash popup lines up with the composer and shows its position and keys.
- The footer shows accept-edits in amber and plan in blue, a context meter that warns at 50% and 80%, and the keys of the current workspace.
- The header shows a state only when it matters: working, needs an answer, or failed after an error. A turn you stop yourself is not called failed.
- Diff previews show line numbers instead of hunk headers, in every layout but `classic`. Other output that starts with `-` or `+` is no longer colored as a diff there.
- Swarm uses spare rows for more agents, and in a small window also the rows of the steps bar and the column titles. Its heading counts the running, done, failed, queued and stopped agents, names the failed ones and shows the visible range. Minimal marks the selected file, shows the parent folder of files with the same name, and opens its panel once there is an edit or a test run to show (`Ctrl+B` hides it). Its sidebar shows the diff of the selected file above the tests, and one line for the session. Its edit rows show the added and removed lines. Focus now shows them for long edits too, where it showed the duration, and its edit rows name the tool.
- Minimal and Swarm limit text to 96 columns, as Focus does. Long table cells wrap instead of being cut.
- The workspaces take their status colors from one table. In dark mode they use the terminal's own background, in light mode they paint one.
- The dark colors of the three workspaces are warmer and softer: light beige text on a warm dark background, for long sessions. The breathing spinner, and code blocks in 24-bit color, follow the theme background in dark mode too.

### Fixed
- Text typed while the bash tool runs a command shows at once, and Enter queues it (slash commands stay in the composer). Before, it only appeared when the command ended.
- A paste that arrives slowly or never ends no longer freezes the window or delays the timeout of a running command.
- The installer requires a matching SHA-256 checksum before unpacking local or downloaded archives.
- Your jgoose folder and its session files are now private to you (folders `0700`, session files `0600`). Before, other users on the same machine could read your conversations. Existing folders and files are tightened the next time jgoose starts or saves them.
- A long folder path no longer pushes the right edge of the start box out of line.
- Tool rows and their output show paths inside the project from the project folder (`out.txt`, not the full path).
- Shift+Tab during a turn applies from the next tool call on. Before, leaving accept-edits only counted once the turn had ended. Subagents that still wait for a free slot follow it too: in plan mode they do not start.
- `/until` runs its check when plan mode was left during the turn and a tool then changed something or ran a command. When plan mode is on at the end of a turn that owes a check, jgoose says that the check was not run, and the next turn outside plan mode runs it.
- Diff previews keep the indentation of unchanged lines.
- Subagents you cancel are shown as stopped, not failed.
- `/context` reports the input tokens of the last request, not the session total.
- `/clear`, `/resume <id>`, `/rewind` and `/compact` show their result in the chat window. It was wiped when the transcript reloaded.
- Symbols such as ✅ and ⭐ count as two columns, so table columns line up.
- Plain mode respects `NO_COLOR`.
- Files changed with `multiedit` are listed by name in the Minimal panel. Before, they shared one row called `multiedit`.
- A model the OpenRouter catalog does not list yet uses the context window of the closest older version in its family, so automatic compaction and the context meter work for it. The Claude subscription's short names (`sonnet`, `opus`, `haiku`) use the window of the newest listed version, and names ending in `[1m]`, which were rejected before, use 1M tokens. Before, the window counted as unknown and automatic compaction never ran. The price of an unlisted model stays unknown.
- With the Claude subscription (`/login claude`), input tokens include the cached part of the prompt, so `/cost`, `/context`, the context meter and automatic compaction use the real prompt size. Before, only the few uncached tokens were counted.

### Performance
- Startup, turns and `grep` are much faster (macOS, measured with a local fake provider): `--version` 12.8 → 5.0 ms, one headless turn 113 → 21 ms, `grep` over a 394 MB tree 483 → 38 ms. libcurl is `dlopen`ed on the first HTTP request instead of being linked, the system prompt no longer spawns `git`/`date`/`uname` (the `.git` files are read directly), the sandbox backend probe is cached in the jgoose home, session and meta saves use a temp file + rename without `fsync`, and `grep` reads at most 4 MB per file and stops once its output is full. Static release builds and Linux still link libcurl directly.

## [0.5.0] - 2026-12-20

**After updating:** `--yes` no longer covers risky actions once a session has read a web page, search result, MCP output or a file outside the project. `-p` scripts that fetch pages and then commit or run unsandboxed commands stop part way; pass `--no-guard` for the old behavior. Web searches after such a read need `--allow websearch`, because `--allow webfetch` no longer covers them.

### Added
- `/themes`: six color sets and seven moving shapes for the status line, with a live preview. The choice is saved.
- Injection guard, on by default: after a session has read a web page, search result, MCP output or outside file, `--yes` and remembered approvals no longer cover risky actions. Contained sandboxed commands and project edits still run, with `.git` read-only. `/guard`, `--no-guard`.
- Proof of done: `--until CMD` and `/until` keep the model working until a command passes, then write a signed receipt. `jgoose receipt verify`.
- `jgoose replay` reruns a past task with other models and compares result, cost and time.
- `/try --check CMD` tests every approach and suggests the cheapest that passes. `/compare keep best`.
- Earned rules: a command approved 5 times in a row can be allowed for good in that project. `/rules`.
- Background runs that survive a closed terminal and a crash: `jgoose bg`, `jgoose jobs`.
- `jgoose fleet` shares a job between machines over ssh and returns each result as a branch.

### Changed
- The status line shows the real step ("[2/5] Running npm test") beside a small dotted loader in pastel colors, and "Done in 48s" when a turn ends. Open tasks are listed under the input box; finished ones leave the list, and the list goes when the turn ends. The swimming goose, its moods and the joke words are gone. Small windows get a one-line version.
- Web searches ask once a session has read untrusted content, because the query could carry private text.
- `--yes` runs that fetch pages and then commit, or run commands with `--no-sandbox`, are now refused part way. Use `--no-guard` for the old behavior.
- `--allow webfetch` no longer covers web searches.
- `/try`, `replay` and `fleet` save results without running the project's git hooks, and refuse to commit when git would run a filter program the run could have edited.

### Fixed
- The status line and its clock stood still while a shell command ran.
- A reply cut off at the output token limit ended the turn, often with no answer at all, and `-p` runs reported success. jgoose now raises the limit and retries, continues half-written answers, and never runs a half-written tool call.
- The pre-commit hook allowed a commit when the review said BLOCK and then ended with an error. Run `jgoose hook install pre-commit` again to update a hook you already have.
- `-p` printed no answer when the session was summarized on the way.
- Esc while a long session was being summarized did not stop the turn.
- `jgoose jobs resume` reported success when the run could not start, and a background run kept its caller's files open.
- `/receipt` did not take quoted paths with spaces.

## [0.4.0] - 2026-12-20

Security release: everyone on 0.3.1 should update.

**After updating:** run `/hooks trust` again in each project that has its own hooks, and `/mcp trust` in each project that has its own MCP servers. `-p` runs that fetch pages or read files outside the project now need `--allow webfetch`, `--allow read` or `--yes`.

### Security
- MCP servers from a project's `.mcp.json` or `.jgoose/mcp.json` started without asking, so opening a cloned repo could run its commands. They now need `/mcp trust`, again after every change.
- Your own hooks in `~/.jgoose/hooks.json` were skipped as untrusted. They always run now.
- Hook trust compares the full file content instead of a 64-bit hash.
- Approval questions show the whole command, and keys typed before a question opens no longer answer it.
- `read`, `grep`, `glob` and `ls` ask before reaching outside the project, and `webfetch` asks per site. A redirect to another site is not followed. `grep` no longer follows file symlinks out of the project.
- File tools can no longer write inside `.git`.
- Shell commands can no longer open your terminal.

### Added
- Offline test suite runner `scripts/test.sh`, unit tests for every module and an end-to-end CLI/TUI test against a fake provider.
- GitHub Actions CI (Linux, macOS) and tag-triggered releases with SHA-256 checksums and build provenance attestations.
- Homebrew tap: `brew install argonloop/tap/jgoose`.
- Speed benchmark against jcode, pi and Claude Code (`bench/`).
- Post-quantum TLS: every HTTPS connection requires hybrid ML-KEM key exchange (X25519MLKEM768), with no classical fallback. `JGOOSE_PQ_TLS=require|prefer|off` and `jgoose --tls-info`. Plain `http://` is refused except to localhost.
- TUI: drag to copy text, `/copy` for the last answer, pastel backgrounds per message kind, reasoning rows no longer make the transcript jump.
- Sandbox for shell commands (macOS `sandbox-exec`, Linux `bwrap`), on by default with `--yes`: `--sandbox`, `/sandbox`.
- `/branch` forks a session. `/try` runs several approaches in parallel worktrees and `/compare` shows and merges them.
- Up to 64 subagent tasks per call, with a live dashboard.
- Piped stdin, `jgoose watch`, `jgoose hook install pre-commit` and `jgoose ssh`.
- Encrypted sessions with post-quantum keys (`jgoose keys`) and a hash-chained audit log (`jgoose audit verify`).
- Local models through Ollama (`--provider local`), a spend cap (`--budget`) and a model router (`/router`).
- `/orchestrate <task>`: split a task across parallel subagents, then integrate and verify the result.
- TUI: mouse wheel and Shift+arrow scrolling, a scrolled view stays put while output streams, reasoning shown as a 3-sentence summary.
- Community files: contributing guide, code of conduct, security policy, issue and PR templates.

### Fixed
- Scrolling, arrow keys, Shift+Tab and pasting cancelled a running shell command and the turn. Only Esc and Ctrl+C do now.
- Tool output containing the text `[cancelled by user]` ended the turn.
- Turns stopped at 100 steps; jgoose now asks whether to continue.
- An empty or cut-off model reply shows a message instead of ending the turn silently.
- Edits keep CRLF line endings.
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

[Unreleased]: https://github.com/argonloop/jgoose/compare/v0.11.0...HEAD
[0.11.0]: https://github.com/argonloop/jgoose/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/argonloop/jgoose/compare/v0.9.0...v0.10.0
[0.9.0]: https://github.com/argonloop/jgoose/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/argonloop/jgoose/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/argonloop/jgoose/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/argonloop/jgoose/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/argonloop/jgoose/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/argonloop/jgoose/compare/v0.3.1...v0.4.0
[0.3.1]: https://github.com/argonloop/jgoose/releases/tag/v0.3.1
