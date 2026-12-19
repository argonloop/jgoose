// MCP client (stdio + streamable HTTP). OWNER: mcp-subagents lane. Keep signatures stable.
namespace mcp;
import std;
import src.types;

// Reads mcp.json files and starts/initializes servers. Safe to call once at startup; errors go to ui::error.
fn start(cfg: const jc::Config&) {}
// Appends ",{tool}" entries (Anthropic tool shape, names "mcp__<server>__<tool>") for every connected tool.
// Appends nothing when there are none. The caller already wrote the leading tools.
fn schema_json(out: u8[>..]&) {}
// True if `name` is an MCP tool.
fn owns(name: const u8[:]) -> bool { return starts_with(name, "mcp__"); }
// Calls the tool; appends its text output. False on error.
fn exec(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&) -> bool { out.append("MCP not available"); return false; }
// Human-readable server/tool status for /mcp.
fn status(out: u8[>..]&) { out.append("no MCP servers configured"); }
// Stops all servers (at exit).
fn stop() {}
