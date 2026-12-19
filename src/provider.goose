// LLM providers. OWNER: providers lane. Keep signatures stable.
namespace provider;
import std;
import src.types;
import src.sys;
import src.ui;

// Sends system + history + tools to cfg.provider, streams text via ui::stream_text,
// and pushes exactly one ASSISTANT jc::Msg (text + tool_use blocks) onto history.
// tools_json: the Anthropic-style tool array from tools::schema_json.
// Returns false with err filled on failure (history untouched).
fn complete(cfg: const jc::Config&, system: const u8[:], tools_json: const u8[:], history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    err.append("provider::complete not implemented");
    return false;
}
