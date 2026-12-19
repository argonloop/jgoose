// Tool registry and implementations. OWNER: tools lane. Keep signatures stable.
namespace tools;
import std;
import src.types;
import src.sys;

// Appends a JSON array of {"name","description","input_schema"} (Anthropic shape).
fn schema_json(out: u8[>..]&) { out.append("[]"); }

// Executes tool `name` with JSON object `input`. Appends output to out.
// Returns true on success, false if the result is an error (out holds the message).
fn exec(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&) -> bool {
    out.append("unknown tool: "); out.append(name);
    return false;
}
