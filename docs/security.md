# Sessions at rest, signatures and the audit log

The post-quantum TLS policy for connections is in the [README](../README.md#post-quantum-tls). This page is about what jgoose stores on disk.

```sh
jgoose keys init        # or /keys init: ML-KEM-768 + ML-DSA-65 keys in ~/.jgoose/keys (dir 0700, private keys 0600)
jgoose keys show        # or /keys: algorithms, SHA-256 fingerprints of the public keys, paths
jgoose audit verify     # or /audit verify [session]: recompute the tool-call hash chain
```

Once keys exist (or with `JGOOSE_ENCRYPT=1`, which creates them), every saved session is written as `<id>.json.pqe` instead of plain JSON: a fresh ML-KEM-768 encapsulation, HKDF-SHA256 to derive an AES-256-GCM key, and the JSON sealed under it. The versioned header (magic, KEM ciphertext, IV) is bound as associated data, so flipping any byte makes the load fail. Each saved file also gets a detached ML-DSA-65 signature (`.sig`), and loading warns when it does not verify. Plain `.json` sessions still load, and `--sessions` and `/resume` work with both.

Every tool call is appended to `~/.jgoose/audit/<session>.jsonl` as `{ts, tool, input_sha256, output_sha256, is_error, prev, hash}` with `hash = SHA-256(prev || line)`. `/audit` shows the last entries, and `/audit verify` reports the first modified, removed or reordered record. With keys, the chain head is signed with ML-DSA, which also catches records cut off the end.

Caveats. The private keys live on the same disk, unencrypted, under the same account. The encryption therefore protects session files that are copied, synced or backed up without `~/.jgoose/keys`; it does not protect against anyone who can read your account's files. The same holds for signatures and the audit log: they detect accidental or third-party edits, but someone with your account can re-sign. Only file contents are encrypted, not names, sizes or timestamps. `/keys init --force` replaces keys and leaves older sealed sessions unreadable. These features need OpenSSL 3.5 or newer; a build against an older libcrypto reports them as unavailable. If keys exist or `JGOOSE_ENCRYPT=1` is set, the save fails when encryption cannot be completed. Without either, sessions are saved as plain JSON.
