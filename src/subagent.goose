// Subagents: parallel child jgoose processes. OWNER: mcp-subagents lane. Keep signatures stable.
namespace subagent;
import std;
import src.types;

// Appends ",{tool}" for the "subagent" tool (Anthropic tool shape).
fn schema_json(out: u8[>..]&) {}
// Runs the subagent tool: spawns `jgoose -p <task> --json --yes` children (parallel), appends their results.
fn exec(cfg: const jc::Config&, input: const u8[:], out: u8[>..]&) -> bool { out.append("subagents not available"); return false; }
