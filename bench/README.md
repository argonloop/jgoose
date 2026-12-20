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
