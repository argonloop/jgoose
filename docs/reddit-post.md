# Reddit launch post — jgoose

## Where to post

| Subreddit | Fit | Notes |
|---|---|---|
| **r/commandline** | primary | Use the "Show" / "Project" flair. They expect the source link and a clear "I built this" statement. |
| **r/ChatGPTCoding** | high | "Show & Tell" flair. This crowd already runs coding agents and will compare. |
| **r/LocalLLaMA** | medium | Only if you lead with the OpenRouter/any-model angle; they care less about the terminal UI. |
| **r/rust / r/golang** | no | Wrong language — Goose isn't Rust or Go. |
| **r/programming** | risky | Strict self-promo rules; only post if the "written in Goose" angle is the story. |

**Flair:** Show / Project / Show & Tell (whichever the sub calls it)

## Title options

1. `I built a terminal coding agent in the Goose language — one 0.9 MB binary, starts in 4.8 ms`
2. `A terminal coding agent that's 0.9 MB and starts in 4.8 ms (written in Goose, MIT)`
3. `Show: jgoose — a coding agent in one native binary, no Node/Python runtime`

---

## Body

**Repo:** https://github.com/argonloop/jgoose

I've been using terminal coding agents for a while and two things kept bugging me: how much they install, and how long they take to start. Claude Code is 337 MB on my machine, pi is 124 MB (plus Node), jcode is 182 MB.

So I wrote **jgoose** in the [Goose language](https://github.com/aardappel/goose) and shipped it as one native binary. No Node runtime, no Python, no `node_modules`. macOS is a universal arm64/x86_64 binary; Linux is statically linked, so it runs on any distro.

```
curl -fsSL https://raw.githubusercontent.com/argonloop/jgoose/master/install.sh | sh
# or
brew install argonloop/tap/jgoose
```

Then `export OPENROUTER_API_KEY=sk-or-...` and run `jgoose`.

**What's in it**

- Full-screen chat: markdown, syntax-highlighted code, colored diffs, live spinner with token count and cost, exact context meter, handles wide characters and live resize
- Tools: `bash`, `read`, `write`, `edit`, `multiedit`, `grep`, `glob`, `ls`, `todo`, `webfetch`, `websearch`, `subagent` (up to 6 parallel child agents)
- `/model` — searchable picker over every OpenRouter model with context size and price, plus direct Anthropic and OpenAI. `/fallback` names a second model when the first keeps failing.
- Safety: three modes on Shift+Tab (normal asks before shell/edit, accept-edits, plan is read-only), `/undo` restores every file the last turn changed, writes are atomic, file tools only write inside the working directory
- `@file` attaches files, `!cmd` runs shell and keeps the output as context, `#note` saves a memory, Ctrl+R searches history
- Sessions save themselves: `/resume`, `/rewind`, `/export`, `/cost`, auto-compaction at 80% of context
- Headless for scripts and CI: `jgoose -p "summarize src/"`, `--json` for one object with result/tokens/cost, `-` reads the prompt from stdin
- Extensible: MCP servers (stdio or HTTP), custom slash commands, Claude Code-style hooks, `AGENTS.md` / `CLAUDE.md` / `JGOOSE.md`

**Speed**

Same prompt, same model (Claude Haiku 4.5), same machine (M1 Max), measured with `hyperfine` — 30 startup runs, 8 turns per agent:

| | startup | one headless turn | peak RSS | install size |
|---|---|---|---|---|
| **jgoose** | **4.8 ms** | **0.83 s** | **9.5 MB** | **0.9 MB** |
| jcode | 10.0 ms | 8.90 s | 76.7 MB | 182.1 MB |
| pi | 229.1 ms | 1.89 s | 142.2 MB | 123.8 MB |
| Claude Code | 14.9 ms | 4.08 s | 270.2 MB | 337.3 MB |

Method and raw numbers are in [`bench/`](https://github.com/argonloop/jgoose/tree/master/bench) — it's my own script, so treat it as one data point, not gospel. `bench/bench.py` is in the repo if you want to re-run it on your machine.

**2-minute demo video:** *(upload `out/jgoose/jgoose.mp4` as a Reddit video post, or link it — the thumbnail is `out/jgoose/jgoose-thumb.png`)*

MIT licensed. v0.3.1 is the first public release; CI runs the offline test suite on Linux and macOS; Homebrew and one-line installers are set up.

**What's missing**

- No Windows binary yet — macOS and Linux only
- The benchmark is one prompt on one machine
- Terminal-only, no GUI
- Single maintainer, early days — expect rough edges

Feedback welcome, especially on the TUI and on anything that feels worse than your current agent.

---

## Suggested first comment (post immediately after submitting)

> A few things people usually ask:
>
> - It talks to OpenRouter, Anthropic, and OpenAI directly. Your key stays in an env var; nothing is proxied through me.
> - It's written in Goose, a memory-safe systems language with no GC and no heap. That's where the size and startup numbers come from.
> - The benchmark is `bench/bench.py` in the repo. Run it on your machine and tell me if I'm wrong.
> - MIT. Issues and PRs welcome.

## Posting checklist

- [ ] Upload the video (`out/jgoose/jgoose.mp4`) or the GIF (`docs/demo.gif`) — a post with a visual does much better
- [ ] Use the thumbnail (`out/jgoose/jgoose-thumb.png`) if the sub lets you pick one
- [ ] Flair set to Show / Project
- [ ] Post the first comment within a minute so questions get answered
- [ ] Reply to every comment in the first few hours — that's what keeps it visible
- [ ] Don't post to more than one sub at once; space them out by a day or two and adjust the intro for each
