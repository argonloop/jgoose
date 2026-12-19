// Session persistence. OWNER: session-cli lane. Keep signatures stable.
namespace session;
import std;
import os;
import src.types;

// New id like "20261219-165500-ab12". Appends to out.
fn new_id(out: u8[>..]&) { out.append("session"); }
// Saves history as JSON to <cfg.home>/sessions/<cfg.session_id>.json. Returns false on IO error.
fn save(cfg: const jc::Config&, history: const jc::Msg[:]) -> bool { return true; }
// Loads a session by id into history (appends). Returns false + err if missing/corrupt.
fn load(cfg: const jc::Config&, id: const u8[:], history: jc::Msg[>..]&, err: u8[>..]&) -> bool { err.append("not implemented"); return false; }
// Appends one line per saved session: "<id>\t<first user prompt, truncated>\n", newest first.
fn list(cfg: const jc::Config&, out: u8[>..]&) {}
