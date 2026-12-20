# Security policy

jgoose runs shell commands, edits files and handles provider API keys, so security reports are taken seriously.

## Supported versions

Only the latest release gets security fixes.

## Reporting a vulnerability

Please do **not** open a public issue. Report privately through GitHub: **Security → Report a vulnerability** on https://github.com/argonloop/jgoose/security/advisories/new.

Include the version (`jgoose --version`), OS, steps to reproduce and the impact. You will get an answer within 7 days, and a fix or mitigation plan once the report is confirmed. Credit is given in the release notes unless you ask otherwise.

## Scope

In scope: escaping the working-directory confinement of the file tools, running tools without the permission prompt when it should appear, API key leaks (logs, sessions, process arguments), hook or MCP config from an untrusted project running without trust, installer or release integrity, and any connection that completes without post-quantum key exchange while `JGOOSE_PQ_TLS=require` (the default).

Out of scope: actions the user explicitly approved, and behavior of the model provider itself.

## Verifying downloads

Every release archive is listed in `SHA256SUMS` (checked by `install.sh`) and has a GitHub build provenance attestation:

```sh
gh attestation verify jgoose-<version>-<platform>.tar.gz --repo argonloop/jgoose
```
