# Unattended work

Reference for running jgoose without someone watching. The short version is in the [README](../README.md#unattended-work).

Parts marked **experimental** work and have tests, but they are new and little used, and their commands and file formats may still change.

## Injection guard

Web pages, search results, MCP servers and files outside the project can contain instructions meant for the model. Once a session has read any of these, `--yes`, "don't ask again" and saved rules no longer cover shell commands, subagents, MCP tools, new sites or outside reads. Those ask again, and `-p` runs refuse them.

Two things still run without a question: edits inside the project, and commands the sandbox fully contains. Contained means three things: no network and no local services, writes only in the project and the temp folders, and nothing left behind that git would run later, outside the sandbox. For the last one the sandbox makes these read-only from that point on: every `.git`, the folder `core.hooksPath` names (husky's `.husky`, also when the name stands in your own git config), and every git config file with the files it includes. So an unattended run cannot commit after it read a web page, and cannot add or change a git hook. `/guard` shows the state, `/guard trust` trusts this session again, `/guard off` or `--no-guard` turns it off.

Where the sandbox cannot protect one of those places, commands ask again instead of running contained:

- a hooks folder or config file behind a link that a command could replace, and a git config that includes a file depending on the branch (`includeIf "onbranch:..."`);
- on Linux, where bubblewrap can only protect what exists: a hooks folder that is named but missing, or that is not directly in the project folder; a project with submodules; a project folder without a `.git` of its own. A linked worktree is covered when its repository is outside the folders a command may write, as it is for `/try`.

Not covered:

- Text inside the project itself (for example a cloned repo's README), and unsandboxed commands that fetch text in a way jgoose does not recognize (it looks for `curl`, `wget` and `gh`).
- What your hooks and your git config go on to run. A husky hook that calls `npm test` runs what `package.json` says, and a filter like `sh ./clean.sh` runs a file of the project. A contained command can change those files like any other file of the project, so look at the changes before your next commit, as you would before running the project's tests.
- A bare repository, or a git directory that is not named `.git`, in a subfolder of the project: its config and hooks stay writable. On macOS a command cannot make a new one; on Linux it can, and it can make a new `.git` in a subfolder too, so a `git` you run inside such a subfolder is not protected there.

## Proof of done

```sh
jgoose -p "fix the failing test" --yes --until "npm test"
jgoose receipt                       # list receipts
jgoose receipt verify <file>         # signature, and whether the audit log contains the run
```

The model cannot finish until the command passes: each failure goes back to it with the output. Then jgoose writes a receipt with the task, the check, the attempts, the cost and the changed files, signed if you have keys (`jgoose keys init`). In a chat, use `/until <command>` and `/until off`.

## Replay, earned rules, background runs, fleet (experimental)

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
- **Fleet** (experimental) brings every result back as a local branch, `jgoose-fleet/<run>/<n>`. Nothing is merged for you. `--forward-keys` sends your API keys to the hosts over ssh. An `@file` in a task you type after `--task` is attached on the host. Tasks that `--split` plans are written by the model and attach nothing; a host of another platform whose own jgoose is older than this rule fails such a task (`unknown flag: --stdin-typed`) until it is updated there.
- **`/try --check "npm test" a | b`** runs the check on every approach and suggests the cheapest one that passes. `/compare keep best` merges it.

## Compiled sessions (experimental)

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

## Benchmarks and self-improvement (tune and improve are experimental)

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
- A check runs what the model wrote. After a run that may have read untrusted content (see [injection guard](#injection-guard)), it runs only where the [sandbox](../README.md#sandbox) keeps it off the network and away from other programs. Elsewhere the check is not run and the run is reported as not judged. What a run reports (its cost, whether it read untrusted content) is kept in the jgoose home, where the run cannot write. A run that leaves no result counts its whole share of `--budget`. A run ends when bench does, so no agent goes on spending after Ctrl+C or after bench is killed. After a plain `kill` or a closed terminal, a command an agent had already started still runs to its own end. A killed bench cannot remove its folders, so the next bench in that home does.
- `bench/tasks` holds five small starter tasks. Tasks made from your own sessions go to `~/.jgoose/bench/tasks`, outside the repository, because they contain your code.
- **tune** (experimental) measures on this project's past sessions that ended with an `--until` check, or on `--tasks DIR`, and needs at least four. Every second task is held back: the model that writes the wordings never sees it. A wording is kept only when `bench compare` calls it better and it is not worse on the held-back tasks. It is stored in `~/.jgoose/tuned`, never in the repository. `jgoose tune show` prints it, `jgoose tune off` removes it, and `JGOOSE_TUNED=off` ignores it for one run. With few tasks the result can still fit only those tasks.
- **improve** (experimental) works in two worktrees of the current commit. It refuses a change that touches `tests/`, `bench/` or `.github/`, and keeps a better change as a local branch `improve/<id>`. Nothing is pushed or merged. 20% of `--budget` goes to the change, 40% to each bench. The change is built and run outside the sandbox, so one proposed by a session that read untrusted content is dropped before it is built.
