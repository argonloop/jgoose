# jcode-goose

A rebuild of [jcode](https://github.com/1jehuang/jcode) (Rust coding agent) in the Goose language.
Core agent only: streaming Anthropic + OpenAI-compatible providers (OpenAI, OpenRouter), tool loop
(bash, read, write, edit, grep, glob, ls, todo), JSON session persistence and resume, REPL and one-shot mode.

    goose build jcode.goose
    ./jgoose "fix the failing test"                 # one-shot
    ./jgoose                                        # REPL, /exit to quit
    ./jgoose --provider openai --model gpt-4o-mini
    ./jgoose --sessions ; ./jgoose --resume <id>

Keys: ANTHROPIC_API_KEY, OPENAI_API_KEY or OPENROUTER_API_KEY. Needs libcurl and a C compiler.
Tests: `goose build tests/<name>.goose && tests/<name>` for tools_test, session_cli_test, provider_test.
See AGENTS.md for layout and Goose gotchas.
