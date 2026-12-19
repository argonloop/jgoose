// File checkpoints for /undo. OWNER: agent-tools lane. Keep signatures stable.
namespace undo;
import std;
import src.types;

// Call before a tool modifies `path` (absolute). Records its current content (or that it did not exist)
// in the checkpoint of the current turn. Cheap no-op if already recorded this turn.
fn snapshot(cfg: const jc::Config&, path: const u8[:]) {}
// Starts a new checkpoint (called by agent::run_turn at the start of each user turn).
fn begin_turn(cfg: const jc::Config&, label: const u8[:]) {}
// Restores every file changed in the most recent checkpoint that has changes; appends a summary. False if nothing to undo.
fn undo(cfg: const jc::Config&, out: u8[>..]&) -> bool { out.append("nothing to undo"); return false; }
// Appends one line per checkpoint, newest first: "<n>. <label> (<k> files)".
fn list(cfg: const jc::Config&, out: u8[>..]&) {}
