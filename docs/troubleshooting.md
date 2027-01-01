# Troubleshooting

## jgoose doctor

```sh
jgoose doctor
```

Checks what most often stops jgoose from working and prints one line per check. A line starts with `ok`, `warn` or `FAIL`.

| Check | What it looks at |
|---|---|
| config | `config.json` parses; which provider, model and endpoint are in use |
| API key | a key is set for the provider (its length is shown, never the key); which variable to set if not |
| TLS | the TLS library and the post-quantum key exchange policy (`JGOOSE_PQ_TLS`) |
| sandbox | which sandbox program is used, and whether a socket on this machine keeps commands from being contained |
| home | the jgoose home folder and its `sessions` folder can be written |
| permissions | `config.json` cannot be changed by other users |
| keys | the `keys` folder and the private keys in it can be read only by you |
| signal | the optional Signal link: whether `signal-cli` is installed and only you can open the Signal key folder (`signal-cli` is not started, so the link itself is not checked) |
| environment | the names of the jgoose variables that are set (not their values) |

The report holds no key and shows your home folder as `~`, so you can paste it into a bug report as it is.

## Request log

```sh
JGOOSE_DEBUG_LOG=/tmp/jgoose-requests.log jgoose -p "hello"
```

Writes one line when a model request starts and one when it ends:

```
1798070400 POST https://openrouter.ai/api/v1/chat/completions model deepseek/deepseek-v4.1-flash, 5120 bytes sent
1798070401   -> HTTP 200 after 830 ms, 1904 bytes read
```

The log never holds headers, keys, prompts or answers. A user name, password or query string in the endpoint address is left out. The file is created so that only you can read it. Requests made through the Claude CLI provider are not logged, because jgoose does not send them itself.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Done. In headless mode (`-p`, `--json`, `--stream-json`): the turn finished with an answer. |
| 1 | The turn or the command failed: a provider error, an empty answer, a spent budget, a session that could not be found. `jgoose doctor` found a problem. |
| 2 | Wrong usage or configuration: an unknown flag, a missing prompt, a `config.json` that does not parse, a data directory (`JGOOSE_HOME`) inside the project. |

Two commands give their own meaning to these numbers:

- `jgoose bench compare`: 0 better or the same, 1 worse or no verdict, 2 unclear.
- A tool call that was refused in a `-p` run does not by itself change the exit code: the model is told and the turn goes on.
- `--json` and `--stream-json` also report `is_error` and `session_saved` in the result, so a script does not need the exit code alone.
