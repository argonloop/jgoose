// Unit tests for src/pqcrypto.goose, src/audit.goose and sealed sessions (src/session.goose).
// Without OpenSSL >= 3.5 the crypto checks are skipped (and plain-JSON compatibility still runs).
import std;
import os;
import src.types;
import src.config;
import src.session;
import src.sys;
import src.pqcrypto;
import src.audit;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn msg1(role: u8, text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = []; bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: [], name: [], text: text });
    return jc::Msg { role: role, blocks: copy(bs) };
}

fn first_text(h: const jc::Msg[:], out: u8[>..]&) { var done = false; for m in h { for b in m.blocks { if !done { out.append(b.text); done = true; } } } }

fn main() {
    var cfg = config::new_config();
    let home = str("/tmp/jgoose-pq-unit-test-", ::time_ns());
    ::make_dir(home); ::make_dir(str(home, "/sessions"));
    cfg.home.append(home);
    cfg.session_id.append("20260101-000000-00aa");
    var h: jc::Msg[>..] = []; h.push(msg1(jc::USER, "secret prompt 42"));

    // A blocked key directory must not turn an explicit encryption request into a plaintext save.
    let p = str(home, "/sessions/20260101-000000-00aa.json");
    let keys = str(home, "/keys");
    check(::write_file(keys, "not a directory"), "block key initialization");
    sys::setenv("JGOOSE_ENCRYPT", "1");
    check(!session::save(cfg, h), "save fails when requested keys cannot be initialized");
    check(!::file_exists(p) && !::file_exists(str(p, ".pqe")), "failed initialization writes no session");
    sys::setenv("JGOOSE_ENCRYPT", "");
    ::delete_file(keys);

    // plain JSON compatibility, no keys
    {
        check(session::save(cfg, h), "plain save");
        check(::file_exists(str(home, "/sessions/20260101-000000-00aa.json")), "plain .json written");
        var l: jc::Msg[>..] = []; var e: u8[>..] = [];
        check(session::load(cfg, "20260101-000000-00aa", l, e), str("plain load ", e));
        var t: u8[>..] = []; first_text(l, t); check(t == "secret prompt 42", "plain roundtrip");
    }
    guard pq::available() else { print("skip crypto tests: OpenSSL >= 3.5 not available"); exit(fails); }

    // sha256 known answer
    { var o: u8[>..] = []; pq::sha256_hex("abc", o); check(o == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256(abc)"); }

    // keys
    {
        var m: u8[>..] = [];
        check(pq::init_keys(cfg, false, m), str("init_keys: ", m));
        var m2: u8[>..] = []; check(!pq::init_keys(cfg, false, m2), "init_keys refuses overwrite");
        check(pq::native_file_mode(str(home, "/keys/kem.key")) == 384, "kem.key mode 0600");
        check(pq::native_file_mode(str(home, "/keys/dsa.key")) == 384, "dsa.key mode 0600");
        check(pq::native_file_mode(str(home, "/keys")) == 448, "keys dir mode 0700");
        var s: u8[>..] = []; pq::show_keys(cfg, s);
        check(find(s, "ML-KEM-768") >= 0 && find(s, "ML-DSA-65") >= 0 && find(s, "fingerprint sha256:") >= 0, "show_keys");
    }

    // sealed session roundtrip, plaintext removed, signature present
    {
        check(session::save(cfg, h), "sealed save");
        check(::file_exists(str(p, ".pqe")) && !::file_exists(p), ".pqe written, plain removed");
        check(::file_exists(str(p, ".pqe.sig")), "detached .sig written");
        var raw: u8[>..] = []; ::read_file(str(p, ".pqe"), raw);
        check(starts_with(raw, "JGPQE1") && find(raw, "secret prompt") < 0, "no plaintext in sealed file");
        var sig: u8[>..] = []; ::read_file(str(p, ".pqe.sig"), sig);
        check(pq::verify(cfg, raw, sig) == 1, "signature verifies");
        var l: jc::Msg[>..] = []; var e: u8[>..] = [];
        check(session::load(cfg, "20260101-000000-00aa", l, e), str("sealed load ", e));
        var t:  u8[>..] = []; first_text(l, t); check(t == "secret prompt 42", "sealed roundtrip");
        var ls: u8[>..] = []; session::list(cfg, ls);
        check(find(ls, "20260101-000000-00aa\tsecret prompt 42") >= 0, str("list shows sealed session: ", ls));
    }

    // tamper detection: flip a byte in the AES ciphertext, then in the header (AAD)
    {
        var raw: u8[>..] = []; ::read_file(str(p, ".pqe"), raw);
        for pos in [raw.len - 20, 8 + 1088 + 3, 10] {
            var bad: u8[>..] = []; bad.append(raw); bad[pos] = bad[pos] ^ 1;
            var o:   u8[>..] = []; var e: u8[>..] = [];
            check(!pq::open(cfg, bad, o, e) && o.len == 0, str("tampered byte ", pos, " rejected"));
            var sig: u8[>..] = []; ::read_file(str(p, ".pqe.sig"), sig);
            check(pq::verify(cfg, bad, sig) == 0, str("signature rejects tampered byte ", pos));
        }
        var o: u8[>..] = []; var e: u8[>..] = [];
        check(pq::open(cfg, raw, o, e), "untampered still opens");
    }

    // wrong key fails
    {
        var other = config::new_config();
        let h2 = str(home, "/other"); ::make_dir(h2); other.home.append(h2);
        var m:   u8[>..] = []; pq::init_keys(other, false, m);
        var raw: u8[>..] = []; ::read_file(str(p, ".pqe"), raw);
        var o:   u8[>..] = []; var e: u8[>..] = [];
        check(!pq::open(other, raw, o, e), str("wrong key rejected: ", e));
        var sig: u8[>..] = []; ::read_file(str(p, ".pqe.sig"), sig);
        check(pq::verify(other, raw, sig) == 0, "signature fails under another key");
    }

    // audit chain
    {
        audit::record(cfg, "bash", "{\"command\":\"ls\"}", "a\nb", false);
        audit::record(cfg, "read", "{\"path\":\"x\"}", "nope", true);
        audit::record(cfg, "write", "{}", "ok", false);
        var o: u8[>..] = [];
        check(audit::verify(cfg, cfg.session_id, o), str("audit verify intact: ", o));
        check(find(o, "3 records") >= 0 && find(o, "head signature: valid") >= 0, str("audit report: ", o));
        var t: u8[>..] = []; audit::tail(cfg, cfg.session_id, 2, t);
        check(find(t, "read ERROR") >= 0 && find(t, "write") >= 0 && find(t, "bash") < 0, str("tail: ", t));

        let ap = str(home, "/audit/", cfg.session_id, ".jsonl");
        var text: u8[>..] = []; ::read_file(ap, text);
        // modify a record
        { var bad: u8[>..] = []; bad.append(text); let i = find(bad, "\"tool\":\"read\""); bad[i + 8] = 'R';
            var r: u8[>..] = []; check(!audit::verify_text(cfg, bad, str(ap, ".head.sig"), r) && find(r, "line 2: hash mismatch") >= 0, str("modified record: ", r)); }
        // delete the middle record
        { let ls = split(text, '\n'); var bad: u8[>..] = []; bad.append(ls[0]); bad.push('\n'); bad.append(ls[2]); bad.push('\n');
            var r: u8[>..] = []; check(!audit::verify_text(cfg, bad, str(ap, ".head.sig"), r) && find(r, "line 2: prev") >= 0, str("deleted record: ", r)); }
        // truncate the last record: chain intact but the signed head no longer matches
        { let ls = split(text, '\n'); var bad: u8[>..] = []; bad.append(ls[0]); bad.push('\n'); bad.append(ls[1]); bad.push('\n');
            var r: u8[>..] = []; check(!audit::verify_text(cfg, bad, str(ap, ".head.sig"), r) && find(r, "head signature: BAD") >= 0, str("truncated log: ", r)); }
    }
    // An existing public key selects encryption even if the key cannot be used.
    {
        let pe = str(p, ".pqe"); let ps = str(pe, ".sig");
        var before: u8[>..] = []; var sig_before: u8[>..] = [];
        check(::read_file(pe, before) && ::read_file(ps, sig_before), "read existing sealed session and signature");
        check(::write_file(str(keys, "/kem.pub"), "invalid public key"), "replace the public key with invalid data");
        h.push(msg1(jc::USER, "new unsaved message"));
        check(!session::save(cfg, h), "save fails if sealing fails");
        check(!::file_exists(p) && !::file_exists(str(p, ".sig")), "failed sealing writes no plaintext or signature");
        var after: u8[>..] = []; var sig_after: u8[>..] = [];
        check(::read_file(pe, after) && after == before, "existing sealed session is unchanged");
        check(::read_file(ps, sig_after) && sig_after == sig_before, "existing sealed signature is unchanged");
    }
    exit(fails);
}
