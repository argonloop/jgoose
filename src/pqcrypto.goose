// Post-quantum crypto (O4, O6): ML-KEM-768 / ML-DSA-65 keys, sealed + signed files. OWNER: crypto lane.
// Natives in native/pqcrypto.{c,h}. Without OpenSSL >= 3.5 available() is false and everything fails softly.
namespace pq;
import std;
import os;
import src.types;

extern fn native_available() -> i32 = "jc_pq_available";
extern fn native_sha256(d: const u8[:], out: u8[>..]&) -> i32 = "jc_pq_sha256";
extern fn native_keygen(alg: const u8[:], pub_key: u8[>..]&, priv_key: u8[>..]&) -> i32 = "jc_pq_keygen";
extern fn native_sign(priv_key: const u8[:], msg: const u8[:], sig: u8[>..]&) -> i32 = "jc_pq_sign";
extern fn native_verify(pub_key: const u8[:], msg: const u8[:], sig: const u8[:]) -> i32 = "jc_pq_verify";
extern fn native_seal(kem_pub: const u8[:], pt: const u8[:], out: u8[>..]&) -> i32 = "jc_pq_seal";
extern fn native_open(kem_priv: const u8[:], blob: const u8[:], out: u8[>..]&) -> i32 = "jc_pq_open";
extern fn native_mkdir_private(path: const u8[:], follow: i32) -> i32 = "jc_pq_mkdir_private";   // follow 0: a symlink is refused
extern fn native_write_private(path: const u8[:], d: const u8[:]) -> i32 = "jc_pq_write_private";
extern fn native_file_mode(path: const u8[:]) -> i32 = "jc_pq_file_mode";

let KEM_ALG = "ML-KEM-768";
let DSA_ALG = "ML-DSA-65";

fn available() -> bool { return native_available() == 1; }

fn hex(d: const u8[:], out: u8[>..]&) {
    let digits = "0123456789abcdef";
    for c in d { out.push(digits[(c >> 4) as i64]); out.push(digits[(c & 15) as i64]); }
}

// Appends lowercase hex SHA-256 of d. False if unavailable.
fn sha256_hex(d: const u8[:], out: u8[>..]&) -> bool {
    var h: u8[>..] = [];
    guard native_sha256(d, h) == 0 else { return false; }
    hex(h, out); return true;
}

fn keys_dir(cfg: const jc::Config&, out: u8[>..]&) { out.append(cfg.home); out.append("/keys"); }
fn key_path(cfg: const jc::Config&, name: const u8[:], out: u8[>..]&) { keys_dir(cfg, out); out.push('/'); out.append(name); }

fn read_key(cfg: const jc::Config&, name: const u8[:], out: u8[>..]&) -> bool {
    var p: u8[>..] = []; key_path(cfg, name, p);
    return ::read_file(p, out) && out.len > 0;
}

// True when a KEM public key exists (sessions are then sealed).
fn have_keys(cfg: const jc::Config&) -> bool {
    var p: u8[>..] = []; key_path(cfg, "kem.pub", p);
    return ::file_exists(p);
}

// Creates <home>/keys (0700) with kem.pub/kem.key and dsa.pub/dsa.key (private files 0600).
// Refuses to overwrite existing keys unless force. Appends a message to msg.
fn init_keys(cfg: const jc::Config&, force: bool, msg: u8[>..]&) -> bool {
    guard available() else { msg.append("post-quantum crypto unavailable (needs OpenSSL >= 3.5)"); return false; }
    guard force || !have_keys(cfg) else { msg.append("keys already exist (use /keys init --force to replace; old sealed sessions become unreadable)"); return false; }
    var d: u8[>..] = []; keys_dir(cfg, d);
    ::make_dir(cfg.home);
    guard native_mkdir_private(d, 0) == 0 else { msg.append(str("cannot create ", d)); return false; }
    var kp: u8[>..] = []; var ks: u8[>..] = []; var dp: u8[>..] = []; var ds: u8[>..] = [];
    guard native_keygen(KEM_ALG, kp, ks) == 0 && native_keygen(DSA_ALG, dp, ds) == 0 else { msg.append("key generation failed"); return false; }
    var ok = true;
    ok = ok && native_write_private(str(d, "/kem.key"), ks) == 0;
    ok = ok && native_write_private(str(d, "/dsa.key"), ds) == 0;
    ok = ok && ::write_file(str(d, "/kem.pub"), kp);
    ok = ok && ::write_file(str(d, "/dsa.pub"), dp);
    guard ok else { msg.append("writing keys failed"); return false; }
    msg.append(str("created ", KEM_ALG, " and ", DSA_ALG, " keys in ", d));
    return true;
}

// Human-readable key summary: algorithms, SHA-256 fingerprints of public keys, paths, modes.
fn show_keys(cfg: const jc::Config&, out: u8[>..]&) {
    var d: u8[>..] = []; keys_dir(cfg, d);
    out.append(str("post-quantum crypto: ", if available() { "available" } else { "unavailable (needs OpenSSL >= 3.5)" }, "\n"));
    guard have_keys(cfg) else { out.append(str("no keys in ", d, " (run /keys init or `jgoose keys init`)\n")); return; }
    for pair in ["kem", "dsa"] {
        let alg = if pair == "kem" { KEM_ALG } else { DSA_ALG };
        var pubk: u8[>..] = [];
        let pp = str(d, "/", pair, ".pub"); let sp = str(d, "/", pair, ".key");
        ::read_file(pp, pubk);
        var fp: u8[>..] = []; sha256_hex(pubk, fp);
        out.append(str(alg, "\n  fingerprint sha256:", fp, "\n  public  ", pp, "\n  private ", sp));
        let m = native_file_mode(sp);
        if m >= 0 { out.append(" (mode "); format_int(out, m, 8, 4, '0'); out.push(')'); }
        else { out.append(" (missing)"); }
        out.push('\n');
    }
}

// Seals pt to the KEM public key. Format and AAD: see native/pqcrypto.h.
fn seal(cfg: const jc::Config&, pt: const u8[:], out: u8[>..]&) -> bool {
    var k: u8[>..] = []; guard read_key(cfg, "kem.pub", k) else { return false; }
    return native_seal(k, pt, out) == 0;
}

// Opens a sealed blob. False + err on missing key, wrong key, or tampering.
fn open(cfg: const jc::Config&, blob: const u8[:], out: u8[>..]&, err: u8[>..]&) -> bool {
    var k: u8[>..] = [];
    guard read_key(cfg, "kem.key", k) else { err.append("no private key to decrypt (keys/kem.key)"); return false; }
    let r = native_open(k, blob, out);
    guard r == 0 else { err.append(if r == -2 { "not a sealed file" } else { "decryption failed (wrong key or tampered file)" }); return false; }
    return true;
}

fn sign(cfg: const jc::Config&, msg: const u8[:], sig: u8[>..]&) -> bool {
    var k: u8[>..] = []; guard read_key(cfg, "dsa.key", k) else { return false; }
    return native_sign(k, msg, sig) == 0;
}

// 1 valid, 0 bad signature, -1 no public key / unavailable.
fn verify(cfg: const jc::Config&, msg: const u8[:], sig: const u8[:]) -> i64 {
    var k: u8[>..] = []; guard read_key(cfg, "dsa.pub", k) && available() else { return -1; }
    return if native_verify(k, msg, sig) == 0 { 1 } else { 0 };
}

// Writes a detached ML-DSA signature of data to path (no-op without keys).
fn sign_file(cfg: const jc::Config&, data: const u8[:], sig_path: const u8[:]) -> bool {
    var sig: u8[>..] = [];
    guard sign(cfg, data, sig) else { return false; }
    return ::write_file_atomic(sig_path, sig);
}
