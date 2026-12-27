# OAuth sign-in

`/login azure` and `/login oauth` use the OAuth device flow. Open the displayed
HTTPS address yourself, check the domain and application, and enter the one-time
code. Never share that code. Esc cancels polling in the TUI. A successful login
switches the current session. `/auth` checks local credentials, not remote validity.
`/logout azure` or `/logout oauth` deletes the matching local credential, not
remote consent. Without an argument, `/login` lets you pick the provider.
`/logout` signs out of the active provider if that is `claude`, `azure` or
`oauth`, and otherwise prints its usage.

## Claude

Install a current [Claude Code CLI](https://code.claude.com/docs/en/setup) on
macOS or Linux. In jgoose, run `/login claude` and complete the CLI's browser
flow. On success, jgoose saves `claude` as the default provider. If you already
signed in with `claude auth login --claudeai`, use `/model sonnet@claude`
or `jgoose --provider claude -p "hello"` instead. `/auth` shows status only.
`/logout claude` asks before signing out of **the shared Claude Code account**.
It does not change the saved provider.

[Anthropic requires subscription authentication to stay in its own client](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use).
The `claude` provider runs the installed CLI for authentication and inference.
The CLI manages OAuth storage, refresh, network connections and usage limits;
jgoose does not read its credential store. `JGOOSE_BASE_URL` and jgoose's TLS
settings do not configure that subprocess. For direct API billing instead, set
`ANTHROPIC_API_KEY` and select `/model @anthropic`.

Each turn passes the conversation and tool descriptions over stdin to `claude -p`
with session persistence and built-in tools disabled. The CLI starts outside the
project and loads user settings only, so a repo's `.claude/settings.json` does not
apply, and `@path` text in the conversation is not expanded into files. Replies arrive as a whole,
not token by token. Tool requests go through jgoose's normal permission checks.
Use `sonnet`, `opus`, `haiku` or a model ID supported by your CLI. Reported cost
is the CLI's estimate, not a subscription invoice.

## Azure OpenAI

Use your own Microsoft Entra public client registration with public client flows
enabled and consent for the Azure AI resource. The user needs inference access
(e.g. Cognitive Services OpenAI User) to an existing Azure OpenAI deployment.
Azure bills usage. Set these public identifiers before starting jgoose:

```sh
export JGOOSE_AZURE_TENANT='<tenant GUID>'
export JGOOSE_AZURE_CLIENT_ID='<application GUID>'
export JGOOSE_AZURE_RESOURCE='<resource name, not URL>'
export JGOOSE_AZURE_DEPLOYMENT='<deployment name>'
./jgoose --provider azure
```

Run `/login azure`. The profile requests `https://ai.azure.com/.default offline_access`
and uses `https://<resource>.openai.azure.com/openai/v1/chat/completions`.
See [device flow](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-device-code)
and [Azure OpenAI authentication](https://learn.microsoft.com/en-us/azure/ai-foundry/openai/how-to/managed-identity).

## Other approved public clients

For a provider supporting RFC 8628, JSON bearer token responses and streaming
OpenAI-compatible chat completions with tools, set the following from its docs:

```sh
export JGOOSE_OAUTH_CLIENT_ID='<public client ID>'
export JGOOSE_OAUTH_DEVICE_URL='https://issuer.example/device'
export JGOOSE_OAUTH_TOKEN_URL='https://issuer.example/token'
export JGOOSE_OAUTH_SCOPE='inference offline_access' # provider-specific, optional
export JGOOSE_OAUTH_BASE_URL='https://api.example/v1'
export JGOOSE_OAUTH_MODEL='<model ID>'
./jgoose --provider oauth
```

Run `/login oauth`. Only configure trusted endpoints. Do not use a client secret,
put secrets in URLs, or override `JGOOSE_BASE_URL`. `/model <id>@oauth` or
`/model <deployment>@azure` saves the model selection for future sessions.

Each client/endpoint/scope combination has a separate macOS Keychain entry
(service `jgoose.oauth.v1`) shared across jgoose homes. Keep those settings in
place to use or remove the entry. Access tokens with `expires_in` refresh on
the next request within 30 seconds of expiry if a refresh token was issued.
Otherwise sign in again after expiry or revocation. No plaintext fallback.
