// User hooks around tool calls. OWNER: agent-tools lane. Keep signatures stable.
namespace hooks;
import std;
import src.types;

// Runs PreToolUse hooks matching `tool`. Returns false (and appends the reason) if a hook blocks the call.
fn pre_tool(cfg: const jc::Config&, tool: const u8[:], input: const u8[:], reason: u8[>..]&) -> bool { return true; }
// Runs PostToolUse hooks matching `tool`; may append hook output to `output`.
fn post_tool(cfg: const jc::Config&, tool: const u8[:], input: const u8[:], output: u8[>..]&, ok: bool) {}
// Human-readable list of configured hooks for /hooks.
fn status(cfg: const jc::Config&, out: u8[>..]&) { out.append("no hooks configured"); }
