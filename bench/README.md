# Agent speed benchmark

![results](results.png)

Editable diagram: [`results.excalidraw`](results.excalidraw) (open at excalidraw.com, File → Open). Raw numbers: [`results.json`](results.json).

Reproduce (macOS, needs `hyperfine`, `OPENROUTER_API_KEY`, and `jcode`, `pi`, `claude` on PATH):

```sh
goose build jgoose.goose
python3 bench/bench.py --turn-runs 8      # writes bench/results.json (~4 min, a few cents of API usage)
python3 bench/diagram.py                  # results.json -> results.excalidraw
bun bench/render.ts bench/results.svg bench/results.png
```

Every agent gets the same prompt in an empty directory, on Claude Haiku 4.5. See the notes in the diagram for how each one was configured.

## Swarm

One `subagent` tool call with 50 tasks, offline against `tests/fixtures/fake_provider.py`. Each child jgoose
makes one bash tool call (`sleep 1; exit 0`) and then answers, so a task takes about 1.3 s. Peak RSS is the
sum over the harness and every jgoose child it spawned, sampled every 100 ms with `ps` (other jgoose
processes on the machine are not counted). The benchmark uses Python 3 and the `openssl` CLI to serve and
authenticate a temporary HTTPS fixture on loopback.

```
goose build jgoose.goose && bench/swarm.sh 50 12    # args: n_tasks, JGOOSE_MAX_PARALLEL
```

Apple M1 Max, macOS 27.3, 2026-12-20:

| JGOOSE_MAX_PARALLEL | wall time | peak total RSS | peak processes | result |
|---|---|---|---|---|
| 12 (default) | 6.4-6.6 s | 234 MB | 13 | 50/50 ok |
| 24 (cap) | 4.4 s | 450 MB | 25 | 50/50 ok |
| 50 (clamped to 24) | 4.2 s | 450 MB | 25 | 50/50 ok |

About 18 MB per running child. The cap of 24 comes from the native process table (32 slots in
`native/shim.h`, shared with MCP servers); when it is full, a queued task waits instead of failing.

## Column charts

`bench/columns.py` draws the same measurements as column diagrams (startup, one headless turn, memory,
install size, swarm) plus the local headless breakdown (per-turn latency, spawned subprocesses, grep):

```
python3 bench/columns.py      # -> bench/perf_columns.svg (+ .png when rsvg-convert is installed)
```

## Startup-path fixes (2026-12-21)

Measured on the same harness as above (Apple M1 Max, macOS 27.3, `tests/fixtures/fake_provider.py`, no model
latency), before -> after:

| Metric | before | after |
|---|---|---|
| `--version` | 12.8 ms | 5.0 ms |
| headless turn, no tool | 113 ms | 20.7 ms |
| headless turn with `--yes` | 145 ms | ~21 ms (probe cached) |
| subprocesses spawned per turn | 5 (`git` x3, `date`, `uname`) | 0 in a non-repo, 1 (`git status` for `dirty`) in a repo |
| `grep` over `upstream-ref` (394 MB, 30 KB output cap) | 483 ms | 38 ms |
| RSS, `--version` | 5.5 MB | 2.1 MB |
| RSS, headless turn | 11.0 MB | 14.8 MB (dlopen'd curl pages) |

What changed:

- `native/shim.h`: `jc_local_date`, `jc_uname_sm`, `jc_read_prefix`; on macOS dev builds libcurl is
  `dlopen`ed on the first HTTP call (`jgoose.build` no longer links it; release/Linux builds still link it).
- `src/gitinfo.goose`: `.git/HEAD`, `packed-refs`, worktrees and `commondir` read directly instead of
  spawning `git rev-parse`.
- `src/agent_memory.goose` / `src/meta.goose` / `src/proof.goose`: use the two above.
- `src/sandbox.goose`: the backend probe is cached in `<home>/sandbox_backend` (name + platform).
- `src/tools.goose`: bounded read, buffer-wide substring scan, stop once `MAX_OUT` is reached.
- `native/shim.h` `jc_write_swap` + `src/session.goose`/`src/meta.goose`: session and meta saves are temp-file +
  rename without `F_FULLFSYNC` (crash-safe; a power cut can lose the last write). Two atomic writes per step
  cost ~40 ms on macOS.

The turn still links libcrypto (native/pqcrypto.c) so keys/sessions work without HTTP.
