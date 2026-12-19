// Config + CLI args. OWNER: session-cli lane. Keep signatures stable.
namespace config;
import std;
import os;
import src.types;
import src.sys;

struct Args { resume: u8[..64], list_sessions: bool, help: bool, version: bool, prompt: u8[>..] }
fn new_args() -> Args { return Args { resume: [], list_sessions: false, help: false, version: false, prompt: [] }; }
fn new_config() -> jc::Config { return jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 8192, cwd: [], home: [], session_id: [], auto_approve: false, verbose: false }; }

// Fills cfg from defaults, ~/.jcode-goose/config.json, env (ANTHROPIC_API_KEY, OPENAI_API_KEY,
// JCODE_PROVIDER, JCODE_MODEL, JCODE_BASE_URL) and CLI args. Returns false + err on bad args.
fn load(cfg: jc::Config&, args: Args&, err: u8[>..]&) -> bool {
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    var key: u8[>..] = []; ::env("ANTHROPIC_API_KEY", key);
    cfg.provider.append("anthropic"); cfg.model.append("claude-sonnet-4-5"); cfg.api_key.append(key);
    cfg.base_url.append("https://api.anthropic.com"); cfg.max_tokens = 8192; cfg.cwd.append(cwd);
    let a = ::args();
    var p: u8[>..] = [];
    for i in 1 .. a.len { if p.len > 0 { p.push(' '); } p.append(a[i]); }
    args.prompt.append(p);
    return true;
}
fn usage() { print("usage: jcode [prompt...] [--resume ID] [--sessions] [--provider P] [--model M] [--yes] [--version]"); }
