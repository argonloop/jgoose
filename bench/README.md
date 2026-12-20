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
processes on the machine are not counted).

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
