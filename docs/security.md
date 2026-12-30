# Sessions at rest, signatures and the audit log

The post-quantum TLS policy for connections is in the [README](../README.md#post-quantum-tls). This page is about what jgoose stores on disk, and about the optional [Signal link](#signal-link).

```sh
jgoose keys init        # or /keys init: ML-KEM-768 + ML-DSA-65 keys in ~/.jgoose/keys (dir 0700, private keys 0600)
jgoose keys show        # or /keys: algorithms, SHA-256 fingerprints of the public keys, paths
jgoose audit verify     # or /audit verify [session]: recompute the tool-call hash chain
```

Once keys exist (or with `JGOOSE_ENCRYPT=1`, which creates them), every saved session is written as `<id>.json.pqe` instead of plain JSON: a fresh ML-KEM-768 encapsulation, HKDF-SHA256 to derive an AES-256-GCM key, and the JSON sealed under it. The versioned header (magic, KEM ciphertext, IV) is bound as associated data, so flipping any byte makes the load fail. Each saved file also gets a detached ML-DSA-65 signature (`.sig`), and loading warns when it does not verify. Plain `.json` sessions still load, and `--sessions` and `/resume` work with both.

Every tool call is appended to `~/.jgoose/audit/<session>.jsonl` as `{ts, tool, input_sha256, output_sha256, is_error, prev, hash}` with `hash = SHA-256(prev || line)`. `/audit` shows the last entries, and `/audit verify` reports the first modified, removed or reordered record. With keys, the chain head is signed with ML-DSA, which also catches records cut off the end.

Caveats. The private keys live on the same disk, unencrypted, under the same account. The encryption therefore protects session files that are copied, synced or backed up without `~/.jgoose/keys`; it does not protect against anyone who can read your account's files. The same holds for signatures and the audit log: they detect accidental or third-party edits, but someone with your account can re-sign. Only file contents are encrypted, not names, sizes or timestamps. `/keys init --force` replaces keys and leaves older sealed sessions unreadable. These features need OpenSSL 3.5 or newer; a build against an older libcrypto reports them as unavailable. If keys exist or `JGOOSE_ENCRYPT=1` is set, the save fails when encryption cannot be completed. Without either, sessions are saved as plain JSON.

## Signal link

`jgoose signal link` adds this computer to your Signal account as a linked device, and `/signal on` connects one open session to it. How to use it is in the [README](../README.md#signal).

**What it can read.** A linked device receives the new messages of the whole account, not only those in the jgoose groups. While connected, `signal-cli` passes them to jgoose, which drops everything that is not addressed to it: they are not shown, saved or sent to the model. To keep your own chats off this computer, link a separate number and set `JGOOSE_SIGNAL_OWNER`.

**Where the keys are.** In `~/.jgoose/signal` (or `JGOOSE_SIGNAL_DIR`), a folder only your account can open. `jgoose keys init` does not encrypt them. Whoever can read that folder can act as the linked device, and that includes commands the model runs: the sandbox limits writes and the network, not reads. Leave the folder out of backups and synced folders.

**Which chat it uses.** `/signal on` asks Signal for a group for the open session, with only you in it, where only admins can add members. If Signal refuses, jgoose uses Note to Self. The file `jgoose-groups` in the key folder stores which group belongs to which session. Anyone you add to a group can read what jgoose writes there from then on, but jgoose ignores their messages.

**Who can prompt and approve.** Anyone who can write in the session's group (or in Note to Self, when that is used) from your account: a person holding your unlocked phone, and every other device or program linked to the account. jgoose checks the account, not the device. The code in an approval question makes sure that an answer fits the question that is open now. It is not a password, because it can be read in that chat on all those devices. With `JGOOSE_SIGNAL_OWNER` the same holds for the owner's account.

**What a phone prompt can do.** It runs in the open session with that session's permissions. Whatever runs there without a question (`--yes`, `--allow`, accept edits, saved rules) also runs without one for the phone. Slash commands, `!shell` and `#memory` lines are refused, and `@file` attaches nothing. A yes from the phone allows one call.

**What leaves this computer.** Answers, errors and the full text of approval questions, which can contain code or secrets. They go through Signal and stay in the chat on your devices until you delete them there. `signal-cli` makes its own TLS connections, for which jgoose cannot enforce post-quantum key exchange. When tested on 2026-12-30, `signal-cli` 0.14.10 from Homebrew on macOS used classical X25519, both to link a device and for `/signal on`. Someone who records that traffic and can later break X25519 can remove the TLS layer and see what it protects, such as connection metadata. The messages inside it are still end-to-end encrypted by Signal, which this test did not examine. Details are in the [README](../README.md#post-quantum-tls).

**To undo it,** type `/signal off`, remove `jgoose` on your phone under Signal > Settings > Linked devices, then delete `~/.jgoose/signal`. The groups stay in Signal until you leave and delete them on your phone.
