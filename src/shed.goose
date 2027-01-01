// /shed <dependency>: replace the few functions a project uses of a library with its own code, then drop the library.
// The checks that must not depend on the model are here; the work itself is the prompt.
namespace shed;
import std;
import src.sys;
import src.branch_try;
import src.gitinfo;

// Parts of names of libraries for cryptography, TLS, keys or sign-in: home-made versions of those are a security hole.
let PARTS = ["crypt", "nacl", "ssl", "tls", "sodium", "dalek", "secp256", "25519", "chacha", "poly1305", "blake2", "blake3", "argon", "jsonwebtoken", "jwt", "kyber",
             "mlkem", "ml-kem", "mldsa", "ml-dsa", "dilithium", "sphincs", "x509", "webpki", "pkcs", "ecdsa", "elliptic", "openpgp", "gnupg", "hkdf", "pbkdf",
             "wireguard", "keyring", "certifi", "paramiko", "ssh", "oauth", "openid", "saml", "webauthn", "passlib", "itsdangerous", "curl"];
// Whole words of a name, for those too short to search for.
let WORDS = ["ring", "aes", "rsa", "dsa", "ecc", "noble", "jose", "jws", "jwe", "jwk", "oqs", "liboqs", "pqc", "pgp", "gpg", "cert", "certs", "sha1", "sha2", "sha3",
             "hmac", "mac", "aead", "gcm", "hpke", "forge", "tink", "nss", "boring", "schannel", "noise", "signal", "otp", "totp", "u2f", "fido", "fido2", "auth", "password", "bcrypt", "sha256", "sha512", "acme", "quic", "quinn"];

fn is_crypto(dep: const u8[:]) -> bool {
    var n: u8[>..] = []; n.append(dep); to_lower(n);
    for p in PARTS { if find(n, p) >= 0 { return true; } }
    var a: i64 = 0;
    for i in 0..n.len + 1 {
        let word = i < n.len && ((n[i] >= 'a' && n[i] <= 'z') || (n[i] >= '0' && n[i] <= '9'));
        if !word { for w in WORDS { if n[a..i] == w[..] { return true; } } a = i + 1; }
    }
    return false;
}

// One package name: it goes into a prompt, so no spaces or shell characters.
fn valid_name(dep: const u8[:]) -> bool {
    guard dep.len > 0 && dep.len <= 200 && dep[0] != '-' else { return false; }
    for c in dep { if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || find("@/._-:+", [c]) >= 0) { return false; } }
    return true;
}

// True if /shed may start; why says what is wrong otherwise.
fn ready(cwd: const u8[:], dep: const u8[:], why: u8[>..]&) -> bool {
    if dep.len == 0 { why.append("usage: /shed <dependency>"); return false; }
    if !valid_name(dep) { why.append("/shed takes one package name"); return false; }
    if is_crypto(dep) { why.append(str("/shed does not replace '", dep, "': cryptography, TLS, keys and sign-in must stay in a maintained library")); return false; }
    var top: u8[>..] = [];
    if !brtry::toplevel(cwd, top) { why.append("/shed needs a git repository, so that a failed attempt can be undone"); return false; }
    var o: u8[>..] = [];
    if brtry::git(top, str(gitinfo::STATUS, "--porcelain --untracked-files=no"), o) != 0 { why.append("git status failed"); return false; }
    if trim(o).len > 0 { why.append(str("/shed needs a clean worktree; commit or stash these first:\n", trim_end(o))); return false; }
    return true;
}

fn prompt(dep: const u8[:], out: u8[>..]&) {
    out.append("Remove the dependency `"); out.append(dep); out.append("` from this project by replacing the small part of it that is used with code of our own.\n\n");
    out.append("Done means: nothing in the project imports it, it is gone from the manifest and the lockfile, behavior is unchanged, and the project's full build and tests pass. The worktree is clean now, so everything in `git diff` at the end is yours.\n\n");
    out.append("Stop and report, without changing anything, if:\n");
    out.append("- it is not a direct dependency of this project, or another dependency still pulls it in (removing it would then save nothing; say which one);\n");
    out.append("- it, or the part we use, does cryptography, TLS, certificates, key handling, password hashing, token signing or sign-in, whatever its name is;\n");
    out.append("- the project uses more than about 5 of its functions or types, or a faithful replacement would need more than about 200 lines, or the part we use handles untrusted input in a format that is hard to parse safely;\n");
    out.append("- its license does not allow the way you would replace it. Write the replacement from its documented behavior; do not copy its source;\n");
    out.append("- the tests fail or there are none before you start. Run them first and keep the result: without a passing run there is nothing to compare with.\n\n");
    out.append("Otherwise:\n");
    out.append("- List every use first: imports, re-exports, macros, config files, build scripts, tests and type-only uses. Search for the import name too, which can differ from the package name.\n");
    out.append("- Before replacing, add tests that pin down what the used functions do for the inputs this project gives them, including edge cases, and see them pass with the library still in place.\n");
    out.append("- Put the replacements in one small file in the project's style, with only what is used. Switch the callers, and run the same tests.\n");
    out.append("- Then remove the dependency with the project's own package manager and run the full build and tests again.\n");
    out.append("- If that is red and you cannot fix it with a small change, undo your changes: restore the tracked files you changed and delete only the files you created. Untracked files that were there before belong to the user.\n\n");
    out.append("Do not commit. Finish with: the functions replaced, lines added, packages removed (count the ones that came with it), build size before and after if the project has a build output, the test results before and after, and a reminder that this code is now ours to maintain.");
}
