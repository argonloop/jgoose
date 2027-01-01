// Slash commands (help texts follow input_help.rs in the reference implementation
// and commands*.rs). OWNER: slash-commands lane. Keep the signatures stable.
namespace commands;
import std;
import os;
import json;
import src.types;
import src.ui;
import src.sys;
import src.oauth;
import src.oauth_claude;
import src.config;
import src.session;
import src.tools;
import src.provider;
import src.commands_prompts;
import src.shed;
import src.agent;
import src.agent_memory;
import src.commands_custom;
import src.undo;
import src.pricing;
import src.mcp;
import src.hooks;
import src.clipboard;
import src.cmd_sandbox;
import src.cmd_signal;
import src.cmd_audit;
import src.cmd_models;
import src.router;
import src.look;
import src.cmd_branch;
import src.cmd_trust;
import src.proof;
import src.branch_tree;

// What the caller (TUI or plain REPL) does after dispatch.
let NONE:        i32 = 0;  // handled; output already shown via ui::info / ui::error
let QUIT:        i32 = 1;  // exit jgoose
let SEND:        i32 = 2;  // send `prompt` to the agent as a user message (e.g. /commit, /plan)
let CLEAR_VIEW:  i32 = 3;  // /cls: clear the rendered transcript only
let RELOAD_VIEW: i32 = 4;  // history replaced (/clear, /resume, /rewind): re-render transcript from history
let SIDE:        i32 = 5;  // /btw: ask `prompt` without keeping it in history

// Messages removed by the last /rewind, restored by /rewind undo.
var rewound: jc::Msg[>..] = [];
// History length at the time of that rewind: restored messages go back at this index.
var rewound_at: i64 = 0;

// ---- command table: name, short description (for /help and autocomplete) ----
// Everyday commands first: autocomplete shows the first eight. SHORT is in the same order.
let NAMES = ["help", "model", "resume", "clear", "compact", "undo", "cost", "ui",
             "info", "context", "usage", "config", "auth", "login", "logout",
             "cls", "rewind", "sessions", "save", "unsave", "rename", "todos", "git",
             "commit", "commit-push", "merge", "plan", "improve", "refactor", "shed", "orchestrate", "review", "fix", "triage", "btw",
             "init", "memory", "permissions", "plan-mode",
             "export", "copy", "fallback", "mcp", "hooks", "signal",
             "sandbox", "audit", "keys", "budget", "router", "effort", "thinking", "local", "branch", "try", "compare",
             "until", "guard", "rules", "receipt", "jobs", "version", "id", "quit", "exit"];
let SHORT = ["Show commands, or /help <command>", "Pick a model (picker), or /model <id>[@provider]", "List or resume sessions (/resume <id>)",
             "Clear conversation and start a fresh session", "Summarize history to free context",
             "Restore files changed by the last turn (/undo list)", "Show session cost, tokens and context use",
             "Preview or switch workspace, or /ui light|dark",
             "Show session metadata and token usage", "Show provider/model/cwd and context size", "Show session token usage",
             "Show config, /config init, /config edit",
             "Show API key and OAuth status", "Sign in (/login claude|azure|oauth)", "Sign out (/logout [provider])", "Clear the rendered view only",
             "Rewind conversation (/rewind N, /rewind undo)", "List saved sessions",
             "Bookmark this session (/save [label])", "Remove this session's bookmark", "Name this session (/rename <name>)",
             "Show the todo list", "Show git status", "Make logical commits (/commit [note])", "Commit then push (/commit-push [note])", "Merge branch into main/master",
             "Draft a plan without implementing (/plan [goal])", "Autonomous improvement loop (/improve [focus])",
             "Refactor loop (/refactor [focus])", "Experimental: replace a small dependency with own code (/shed <dependency>)", "Split a task across parallel subagents (/orchestrate <task>)", "Review current changes (/review [focus])", "Recover when the model cannot continue (/fix [note])",
             "Triage GitHub issues (/triage [focus])", "Ask a side question (/btw <question>)",
             "Analyse the repo and write JGOOSE.md",
             "Show loaded instruction files (AGENTS.md, CLAUDE.md, JGOOSE.md)", "Show permission mode and session allow-list",
             "Toggle plan mode (read-only research and planning)",
             "Write the session as markdown (/export [path])", "Copy the last answer to the clipboard",
             "Show/set the fallback model (/fallback <model>|off)",
             "Show MCP servers and tools", "Show configured tool hooks", "Connect this session to Signal on your phone (/signal on|off|status)",
             "Sandbox for tools (/sandbox on|off|status)", "Tamper-evident activity log (/audit verify)", "Post-quantum keys (/keys init|show)",
             "Session spending cap (/budget <usd>|off)", "Pick cheap or strong model per turn (/router on|off)",
             "How hard the model thinks (/effort low|medium|high|off)", "How much reasoning to show (/thinking short|full)", "Use a local model (/local [model])",
             "Branch the session at a message (/branch [N])", "Try two approaches in parallel worktrees (/try a | b)", "Compare /try results",
             "A turn is done only when this command passes (/until <command>|off)", "Injection guard (/guard on|off|trust)",
             "Commands always allowed in this project (/rules remove <n>)", "Receipts of checked work (/receipt verify <file>)",
             "Background runs (/jobs show|log|stop|resume <id>)",
             "Show jgoose version", "Show session ID and version", "Exit jgoose", "Exit jgoose"];
let UNAVAILABLE = ["fast", "mobile", "cloud", "cache", "provider-test-coverage", "refresh-model-list", "agents", "swarm-prompt",
                   "subagent", "observe", "splitview", "merge-remote-release", "fast-release", "fast-macos-release", "remote-release",
                   "catchup", "back", "subagent-model", "autoreview", "autojudge", "judge", "log", "goals", "swarm", "loop",
                   "overnight", "jarvis", "voice", "dictate", "poke", "transfer", "reload", "restart", "rebuild", "selfdev", "fork",
                   "split", "subscription", "hosted", "subscribe", "changelog", "alignment", "compact-notifications",
                   "show-agentgrep-output", "latex", "tool-call-details", "reset", "account", "client-reload",
                   "server-reload", "continue"];

// Offline fallback only; /model fetches the live catalog from the provider.
let MODELS_ANTHROPIC = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"];
let MODELS_OPENAI = ["gpt-5.5", "gpt-5.4", "gpt-5.4-mini"];
let MODELS_OPENROUTER = ["anthropic/claude-sonnet-5.5", "anthropic/claude-opus-5.5", "openai/gpt-6.3-astra",
                         "x-ai/grok-4.7", "z-ai/glm-5.4", "moonshotai/kimi-k3.1-pro"];

// The command an alias stands for (names without the slash). Any other name comes back unchanged.
fn alias_of(name: const u8[:]) -> const u8[:] {
    if name == "tui" || name == "themes" { return "ui"; }
    if name == "models" { return "model"; }
    return name;
}

// Detailed help for each command. False if unknown.
let LOGIN_HELP = "/login claude|azure|oauth\nSign in and switch provider for this session. claude: sign in through the installed Claude Code CLI and save as default. azure / oauth: browser device code, requires macOS Keychain and client settings (see docs/oauth.md).";

fn long_help(name: const u8[:], out: u8[>..]&) -> bool {
    if name == "help" { out.append("/help\nShow general command list.\n\n/help <command>\nShow detailed help for one command."); }
    else if name == "quit" || name == "exit" { out.append("/quit  or  /exit\nExit jgoose."); }
    else if name == "version" { out.append("/version\nShow jgoose version/build details."); }
    else if name == "id" { out.append("/id\nShow session ID and version details."); }
    else if name == "info" { out.append("/info\nShow session metadata and token usage."); }
    else if name == "context" { out.append("/context\nShow the session context snapshot: provider, model, working directory, message and block counts, and approximate context size."); }
    else if name == "usage" { out.append("/usage\nShow input/output tokens used by this session (as reported by the provider)."); }
    else if name == "config" { out.append("/config\nShow active configuration.\n\n/config init\nCreate default config file.\n\n/config edit\nShow the config path to open in $EDITOR."); }
    else if name == "model" { out.append("/model  (also /models)\nOpen the model picker: direct models first (Claude account, local, Anthropic, OpenAI), then every OpenRouter model, type to search (plain mode: prints the list).\n\n/model <id>\nSwitch to that model id.\n\n/model <id>@<provider>\nSwitch model and provider (anthropic | claude | openai | openrouter | azure | oauth).\n\n/model ?<filter>\nPrint the models whose id contains <filter>."); }
    else if name == "login" || name == "logout" { out.append(str(LOGIN_HELP, "\n/logout [claude|azure|oauth] signs out (claude affects the shared CLI account).")); }
    else if name == "auth" { out.append("/auth\nShow authentication status for API keys and OAuth profiles. Keys are never printed."); }
    else if name == "clear" { out.append("/clear\nClear current conversation and display; starts a fresh session."); }
    else if name == "cls" { out.append("/cls\nClear the rendered view only. The model keeps its full context; nothing is sent or forgotten."); }
    else if name == "rewind" { out.append("/rewind\nShow numbered conversation history.\n\n/rewind N\nRewind to message N (drops everything after it).\n\n/rewind undo\nUndo the most recent rewind and restore the removed messages."); }
    else if name == "resume" { out.append("/resume\nList saved sessions.\n\n/resume <id>\nLoad that session into this conversation and continue it."); }
    else if name == "sessions" { out.append("/sessions\nList saved sessions, newest first."); }
    else if name == "save" { out.append("/save\nBookmark the current session.\n\n/save <label>\nBookmark with a custom label for easy identification."); }
    else if name == "unsave" { out.append("/unsave\nRemove the bookmark from the current session."); }
    else if name == "rename" { out.append("/rename <session name>\nSet a custom display title for the current session.\n\n/rename --clear\nClear the custom name."); }
    else if name == "todos" { out.append("/todos\nShow the current session's todo list."); }
    else if name == "git" { out.append("/git\nShow git status --short --branch for the current session working directory.\n\n/git status\nAlias for /git."); }
    else if name == "commit" { out.append("/commit [files or note]\nAsk the agent to inspect current uncommitted changes and create interactive, logical commits.\n\nThe agent should group related files or hunks, preserve unrelated work, validate as appropriate, and report the commits created plus anything left uncommitted."); }
    else if name == "commit-push" { out.append("/commit-push [files or note]\nSame as /commit, then push the new commits to the remote tracking branch.\n\nIt will not force-push or rewrite already-pushed history, and reports the commits created plus the push result."); }
    else if name == "merge" { out.append("/merge\nAsk the agent to merge the current branch into main/master, then leave HEAD on that destination branch.\n\nRequires a clean worktree and an attached branch. Stops on conflicts. Uncommitted changes are never auto-committed or stashed. Nothing is pushed and no branches are deleted."); }
    else if name == "plan" { out.append("/plan [goal]\nDraft a plan without implementing anything. The model inspects the repo, then presents a structured plan (Goal, Scope, Approach, Validation, Open questions).\n\nNothing is edited: it stops after presenting the plan. Once you approve, it converts the plan into a todo list and starts the work.\n\n/plan with no goal plans the task currently in focus."); }
    else if name == "improve" { out.append("/improve [focus]\nStart an autonomous repo-improvement loop. The model inspects the project, writes a ranked todo list, implements the highest-leverage safe improvements, validates them, then keeps going until further work has diminishing returns."); }
    else if name == "refactor" { out.append("/refactor [focus]\nStart a refactor loop aimed at moving the repo toward a practical 10/10. The agent inspects the project, writes a ranked refactor todo list, implements the best safe refactors, and validates each batch."); }
    else if name == "shed" { out.append("/shed <dependency>   (experimental)\nDrop a library the project uses only a little of. The agent finds the functions in use, pins their behavior with tests, writes small replacements, switches the callers, removes the library and runs the tests again.\n\nNeeds a git repository without uncommitted changes, and passing tests. It stops when the project uses more than a few functions, and undoes its changes when the tests stay red. Nothing is committed.\n\nCryptography, TLS, keys and sign-in are refused. You maintain the replacement from then on."); }
    else if name == "orchestrate" { out.append("/orchestrate <task>\nCoordinate a larger task with parallel subagents. The agent inspects the repo, splits the task into independent parts with disjoint files, runs them through the subagent tool (up to 64 tasks, 12 at once by default), then integrates the reports, resolves conflicts and verifies the combined result with builds and tests.\n\nSubagents inherit your permission mode and session allow-list. If they cannot edit files, they do research and analysis and the main agent makes the edits."); }
    else if name == "copy" { out.append("/copy\nCopy the last assistant answer to the clipboard (pbcopy, wl-copy, xclip or xsel, plus OSC 52 for terminals over SSH).\n\nIn the chat window you can also drag over any text with the mouse: it is copied when you let go."); }
    else if name == "review" { out.append("/review [files or focus]\nAsk the agent for a skeptical, read-only review of the current changes.\n\nOptional text narrows the review, for example /review src/tui.goose."); }
    else if name == "fix" { out.append("/fix [note]\nRun recovery when the model cannot continue: the agent re-reads the conversation and repo state and continues from where it stopped."); }
    else if name == "triage" { out.append("/triage [focus]\nTriage open GitHub issues for the current repo, then autonomously fix the safe ones.\n\nOptional focus text narrows the triage, for example /triage only crash reports."); }
    else if name == "btw" { out.append("/btw <question>\nAsk a side question without derailing the current session. The question and answer are not kept in history."); }
    else if name == "compact" { out.append("/compact\nForce context compaction now: summarizes the conversation into one exchange."); }
    else if name == "export" { out.append("/export\nWrite this session as markdown to ./jgoose-<session>.md: user and assistant text, tool calls as collapsed details with input and output (thinking omitted).\n\n/export <path>\nWrite to <path> instead."); }
    else if name == "undo" { out.append("/undo\nRestore the files changed in the most recent turn that changed files.\n\n/undo list\nList the checkpoints, newest first."); }
    else if name == "cost" { out.append("/cost\nShow the session cost in USD, input/output tokens, and the last request's context use against the model's context window."); }
    else if name == "fallback" { out.append("/fallback\nShow the fallback model.\n\n/fallback <model>[@provider]\nUse <model> when a request still fails after retries (saved in config.json).\n\n/fallback off\nDisable the fallback."); }
    else if name == "mcp" { out.append("/mcp\nShow MCP servers (from mcp.json) and their tools.\n\n/mcp trust\nTrust this project's .mcp.json / .jgoose/mcp.json and start its servers."); }
    else if name == "hooks" { out.append("/hooks\nShow configured PreToolUse/PostToolUse hooks.\n\n/hooks trust\nTrust this project's hooks so they run."); }
    else if name == "init" { out.append("/init\nAsk the agent to analyse the repository and write (or improve) JGOOSE.md, which is loaded into future sessions' system prompt."); }
    else if name == "memory" { out.append("/memory\nShow the instruction files loaded into the system prompt (AGENTS.md, CLAUDE.md, JGOOSE.md) and the global memory path.\n\n#<note>\nAppend a project note to ./JGOOSE.md."); }
    else if name == "permissions" { out.append("/permissions\nShow the permission mode, --yes state and the tools allowed for this session.\n\n/permissions reset\nClear the session allow-list."); }
    else if name == "plan-mode" { out.append("/plan-mode\nToggle plan mode: read-only research and planning, write/edit/bash are refused."); }
    else if name == "thinking" { out.append("/thinking\nShow the current setting.\n\n/thinking short\nShow reasoning as a 3-sentence summary (the default).\n\n/thinking full\nShow the whole reasoning text. Saved in config.json."); }
    else if name == "ui" { out.append("/ui [focus|minimal|swarm|light|dark]  (also /tui, /themes)\nPreview with ↑↓, Enter to save, Esc to cancel. Press 1–3 to switch directly.\nFocus: quiet chat with clickable tool previews. Minimal: compact chat with optional edits and tests. Swarm: agents and tasks.\nCtrl+O toggles tool output. In Minimal and Swarm, Ctrl+B toggles the panel and Ctrl+N/P selects a row.\n/ui light and /ui dark switch the colours of the workspaces. Dark is the default."); }
    else if cmdsb::help(name, out) || cmdsig::help(name, out) || cmdau::help(name, out) || cmdmd::help(name, out) || cmdbr::help(name, out) || cmdtr::help(name, out) {}
    else {
        for u in UNAVAILABLE { if u == name { out.append(str("/", name, "\nNot available in jgoose.")); return true; } }
        return false;
    }
    return true;
}

// ---- helpers ----
fn text_msg(role: u8, text: const u8[:]) -> jc::Msg { return agent::ctext_msg(role, text); }

// A user prompt (as opposed to a tool-result carrier) has a TEXT block.
fn is_prompt(m: const jc::Msg&) -> bool { return brtree::is_prompt(m); }

fn first_text(m: const jc::Msg&, out: u8[>..]&, n: i64) {
    for b in m.blocks { if b.kind == jc::TEXT { ui::oneline(out, b.text, n); return; } }
}

fn count_prompts(history: const jc::Msg[:]) -> i64 { return brtree::count_prompts(history); }

// Commands that change the conversation, files, git or sign-in, or quit. In the chat window, Enter on a partial name
// only completes these, and a second Enter runs them: "/c" must not clear the conversation.
fn completes_first(name: const u8[:]) -> bool {
    let names = ["/clear", "/compact", "/undo", "/rewind", "/logout", "/unsave", "/export", "/init", "/commit", "/commit-push",
                 "/merge", "/improve", "/refactor", "/shed", "/fix", "/triage", "/quit", "/exit"];
    for n in names { if n == name { return true; } }
    return false;
}

fn new_session(cfg: jc::Config&) {
    var id: u8[>..] = []; session::new_id(id); cfg.session_id.clear(); cfg.session_id.append(id);
    rewound.clear();
}

fn bookmarks_path(cfg: const jc::Config&, out: u8[>..]&) { out.append(cfg.home); out.append("/bookmarks.json"); }

struct Bm { id: u8[..64], saved: bool, label: u8[..256], name: u8[..256] }

fn load_bookmarks(cfg: const jc::Config&, bms: Bm[>..]&) {
    var p:    u8[>..] = []; bookmarks_path(cfg, p);
    var text: u8[>..] = [];
    guard ::read_file(p, text) else { return; }
    var r = json::reader(text);
    var scratch: u8[>..] = [];
    json::each_member(r) { key =>
        var b = Bm { .. };
        b.id.append(key);
        json::each_member(r) { k =>
            if k == "saved" { b.saved = json::read_bool(r); }
            else if k == "label" { scratch.clear(); b.label.append(json::read_string(r, scratch)); }
            else if k == "name" { scratch.clear(); b.name.append(json::read_string(r, scratch)); }
            else { json::skip(r); }
        };
        bms.push(b);
    };
    json::finish(r);
}

fn save_bookmarks(cfg: const jc::Config&, bms: const Bm[:]) -> bool {
    var out: u8[>..] = []; out.push('{');
    var first = true;
    for b in bms {
        guard b.saved || b.name.len > 0;
        if !first { out.push(','); } first = false;
        out.append("\n");
        json::format_key(out, b.id);
        out.push('{'); json::format_key(out, "saved"); json::format_bool(out, b.saved);
        out.push(','); json::format_key(out, "label"); json::format_string(out, b.label);
        out.push(','); json::format_key(out, "name"); json::format_string(out, b.name); out.push('}');
    }
    out.append("\n}\n");
    var p: u8[>..] = []; bookmarks_path(cfg, p);
    return ::write_file_atomic(p, out);
}

// Index of the current session's bookmark, adding an empty one if missing.
fn bookmark_index(cfg: const jc::Config&, bms: Bm[>..]&) -> i64 {
    var i = 0;
    while i < bms.len { if bms[i].id == cfg.session_id { return i; } i++; }
    var b = Bm { .. };
    b.id.append(cfg.session_id);
    bms.push(b);
    return bms.len - 1;
}

fn key_set(name: const u8[:]) -> bool { var k: u8[>..] = []; return ::env(name, k) && k.len > 0; }

// Sections of /help: a title, a tab, then command names from NAMES. A name missing here is listed under "Other".
let GROUPS = ["Session\tresume sessions clear compact rewind branch save unsave rename export copy cls info id quit",
              "Model and cost\tmodel effort thinking local router fallback cost budget usage context",
              "Changes and git\tundo git commit commit-push merge review try compare",
              "Agent tasks\tplan plan-mode orchestrate improve refactor shed fix triage btw until receipt jobs todos",
              "Safety\tpermissions rules sandbox guard hooks audit keys",
              "Setup\thelp ui config auth login logout init memory mcp signal version"];
fn help_row(out: u8[>..]&, name: const u8[:]) {
    for i in 0..NAMES.len {
        if NAMES[i] == name {
            out.append("  /"); out.append(name);
            var w = 14 - name.len; while w > 0 { out.push(32); w--; }
            out.append(SHORT[i]);
            if name == "quit" { out.append(" (also /exit)"); }
            out.push('\n');
        }
    }
}
fn in_group(name: const u8[:]) -> bool {
    if name == "exit" { return true; }   // shown on the /quit row
    var hit = false;
    for g in GROUPS {
        let _title, names, _f = split_once(g, '\t');
        each_split(names, ' ') { if it == name { hit = true; } };
    }
    return hit;
}
fn show_help(cfg: const jc::Config&, out: u8[>..]&) {
    out.append("Commands (type /help <command> for details):\n");
    for g in GROUPS {
        let title, names, _f = split_once(g, '\t');
        out.push('\n'); out.append(title); out.push('\n');
        each_split(names, ' ') { help_row(out, it); };
    }
    var other = false;
    for i in 0..NAMES.len {
        if !in_group(NAMES[i]) {
            if !other { out.append("\nOther\n"); other = true; }
            help_row(out, NAMES[i]);
        }
    }
    var cl: u8[>..] = []; list_custom(cfg, cl);
    amem::report();   // command files left out of the list
    if cl.len > 0 {
        out.append("\nCustom commands (~/.jgoose/commands, then the project's .jgoose/commands and .claude/commands)\n");
        each_split(cl, '\n') { guard it.len > 0; let n, d, _h = split_once(it, '\t');
            out.append(str("  ", n)); var w = 15 - n.len; while w > 0 { out.push(32); w--; } out.append(d); out.push('\n'); };
    }
}

// Live models for the signed-in Claude account: "id\tname · description\n" per model. The CLI answers the
// stream-json initialize request without running a model turn. Aliases are merged by resolved model id.
fn claude_models(rows: u8[>..]&) -> bool {
    guard oclaude::status() == "signed in" else { return false; }
    var raw: u8[>..] = [];
    oclaude::run("-p --input-format stream-json --output-format stream-json --verbose --no-session-persistence --strict-mcp-config --tools ''",
                 "{\"type\":\"control_request\",\"request_id\":\"models\",\"request\":{\"subtype\":\"initialize\"}}\n", 10, raw);
    var seen: u8[>..] = []; seen.push('\n');
    each_split(raw, '\n') {
        guard it.len > 0 && it[0] == '{';
        var doc: json::Node[>..] = []; var dec: u8[>..] = [];
        let root, _e = json::parse(it, doc, dec);
        guard root;
        let kind, _k = json::as_string(json::member(root, "type"));
        guard kind == "control_response";
        let models = json::member(json::member(json::member(root, "response"), "response"), "models");
        guard models;
        json::each(models) { m =>
            let value, ok = json::as_string(json::member(m, "value"));
            guard ok && value.len > 0 && value != "default";
            let resolved, has = json::as_string(json::member(m, "resolvedModel"));
            let id = if has && resolved.len > 0 { resolved } else { value };
            guard find(seen, str("\n", id, "\n")) < 0;
            seen.append(id); seen.push('\n');
            let name, _n = json::as_string(json::member(m, "displayName"));
            let desc, _d = json::as_string(json::member(m, "description"));
            rows.append(id); rows.push('\t'); rows.append(name); rows.append(" · "); rows.append(desc); rows.push('\n');
        };
    };
    return rows.len > 0;
}

fn claude_ids(ids: u8[>..]&) -> bool {
    var rows: u8[>..] = [];
    guard claude_models(rows) else { return false; }
    each_split(rows, '\n') { guard it.len > 0; let id, _d, _h = split_once(it, '\t'); ids.append(id); ids.push('\n'); };
    return ids.len > 0;
}

// Live model ids from the active provider's GET {base_url}/models (OpenAI, OpenRouter and Anthropic
// all answer {"data":[{"id":...}]}), in the provider's order (newest first on OpenRouter/Anthropic).
fn fetch_models(cfg: const jc::Config&, ids: u8[>..]&) -> bool {
    if cfg.provider == "claude" || oauth::supported(cfg.provider) { return false; }
    let anthropic = cfg.provider == "anthropic";
    var url: u8[>..] = []; url.append(cfg.base_url);
    if anthropic { url.append("/v1/models?limit=100"); } else { url.append("/models"); }
    var h: u8[>..] = [];
    provider::auth_headers(cfg, h);
    var body: u8[>..] = [];
    let st = sys::http("GET", url, h, "", 15, body);
    guard st >= 200 && st < 300 else { return false; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(body, doc, dec);
    guard root else { return false; }
    let data = json::member(root, "data");
    guard data else { return false; }
    json::each(data) { m =>
        let id, ok = json::as_string(json::member(m, "id"));
        if ok && find(id, ":") < 0 { ids.append(id); ids.push('\n'); }
    };
    return ids.len > 0;
}

fn show_models(cfg: const jc::Config&, filter: const u8[:], out: u8[>..]&) {
    out.append(str("current: ", config::provider_label(cfg), " · ", cfg.model, "\n"));
    var ids: u8[>..] = [];
    if oauth::supported(cfg.provider) { out.append("Enter the model or deployment ID from your provider.\n"); }
    else if (cfg.provider == "claude" && claude_ids(ids)) || fetch_models(cfg, ids) {
        var total = 0; var line: u8[>..] = [];
        each_split(ids, '\n') {
            guard it.len > 0;
            guard filter.len == 0 || find(it, filter) >= 0;
            total++;
            if line.len + it.len + 2 > 100 { out.append(line); out.push('\n'); line.clear(); }
            line.append("  "); line.append(it);
        };
        if line.len > 0 { out.append(line); out.push('\n'); }
        out.append(str("  (", total, " models", if filter.len > 0 { str(" matching '", filter, "'") } else { str("; narrow with /model ?<filter>") }, ")\n"));
        if total == 0 { out.append(str("  no models match '", filter, "'\n")); }
    } else if cfg.provider == "claude" {
        let auth = oclaude::status();
        out.append(str("Could not fetch the Claude model list (", auth, "); check /auth or run /login claude\n"));
    } else {
        out.append("(could not fetch the live list; offline fallback)\n");
        out.append("anthropic:"); for m in MODELS_ANTHROPIC { out.append(" "); out.append(m); } out.push('\n');
        out.append("openai:"); for m in MODELS_OPENAI { out.append(" "); out.append(m); } out.push('\n');
        out.append("openrouter:"); for m in MODELS_OPENROUTER { out.append(" "); out.append(m); } out.push('\n');
    }
    out.append("switch: /model <name>  or  /model <name>@<anthropic|claude|openai|openrouter|azure|oauth>");
}

// Picker rows for the TUI /model picker: "id@provider\tdetails\n" per model.
// Direct models first (signed-in Claude account, Ollama, Anthropic/OpenAI when their keys are set),
// then all OpenRouter models (public catalog, with context size and $/1M input+output). Returns false if nothing could be fetched.
fn fmt_price(out: u8[>..]&, per_token: const u8[:]) {
    let v, ok = parse_flt(per_token);
    guard ok && v >= 0.0 else { out.append("?"); return; }
    var b: u8[>..] = []; format_flt(b, v * 1000000.0, 2); out.append("$"); out.append(b);
}
fn model_items(cfg: const jc::Config&, out: u8[>..]&) -> bool {
    var any = false;
    block {   // models offered to the signed-in Claude account
        var rows: u8[>..] = [];
        guard claude_models(rows) else { break; }
        each_split(rows, '\n') {
            guard it.len > 0;
            let id, details, _h = split_once(it, '\t');
            out.append(str(id, "@claude\t", details, " · Claude Code (OAuth)\n")); any = true; };
    }
    block {   // local models (Ollama), when the server answers
        var base: u8[>..] = []; cmdmd::local_base(cfg, base);
        var ids:  u8[>..] = [];
        guard cmdmd::local_models(base, ids) else { break; }
        each_split(ids, '\n') { guard it.len > 0; out.append(str(it, "@local\tlocal model · free\n")); any = true; };
    }
    for prov in ["anthropic", "openai"] {
        var k: u8[>..] = [];
        guard ::env(if prov == "anthropic" { "ANTHROPIC_API_KEY" } else { "OPENAI_API_KEY" }, k) && k.len > 0;
        var c = copy(cfg);
        config::set_provider_defaults(c, prov);
        c.api_key.clear(); c.api_key.append(k);
        var ids: u8[>..] = [];
        guard fetch_models(c, ids);
        each_split(ids, '\n') {
            guard it.len > 0;
            var junk = false;
            for w in ["tts", "transcribe", "image", "audio", "embedding", "moderation", "realtime", "dall-e", "whisper", "search", "davinci", "babbage", "sora"] { if find(it, w) >= 0 { junk = true; } }
            guard !junk;
            out.append(str(it, "@", prov, "\tdirect ", prov, " API\n")); any = true; };
    }
    // OpenRouter last: hundreds of rows that would bury the direct models
    block {
        var body: u8[>..] = [];
        let st = sys::http("GET", "https://openrouter.ai/api/v1/models", "", "", 20, body);
        guard st >= 200 && st < 300 else { break; }
        var doc: json::Node[>..] = []; var dec: u8[>..] = [];
        let root, _e = json::parse(body, doc, dec);
        guard root else { break; }
        let data = json::member(root, "data");
        guard data else { break; }
        json::each(data) { m =>
            let id, ok = json::as_string(json::member(m, "id"));
            guard ok;
            let name, _n = json::as_string(json::member(m, "name"));
            let ctx, _c = json::as_i64(json::member(m, "context_length"));
            let pin, _p = json::as_string(json::member(json::member(m, "pricing"), "prompt"));
            let pout, _q = json::as_string(json::member(json::member(m, "pricing"), "completion"));
            out.append(id); out.append("@openrouter\t");
            out.append(name); out.append(" · ");
            if ctx >= 1000000 { out.append(str(ctx / 1000000, "M")); } else { out.append(str(ctx / 1000, "k")); }
            out.append(" ctx · "); fmt_price(out, pin); out.append(" in / "); fmt_price(out, pout); out.append(" out per 1M\n");
            any = true;
        };
    }
    return any;
}

// Public wrapper so the TUI picker can switch to "id@provider".
fn select_model(cfg: jc::Config&, spec: const u8[:]) { switch_model(cfg, spec); }

fn save_theme(cfg: const jc::Config&) {
    if config::save_theme(cfg) { ui::hint(str("Workspace: ", look::LABELS[look::workspace - 1])); }
    else { ui::error("Workspace changed for this session only: cannot write config.json"); }
}

fn switch_model(cfg: jc::Config&, arg: const u8[:]) {
    let name, prov, has = split_once(arg, '@');
    if has {
        guard config::is_provider(prov) else {
            ui::error(str("unknown provider: ", prov, " (anthropic | claude | openai | openrouter | azure | oauth | local)")); return;
        }
        if config::provider_label(cfg) != "local" || (prov != "local" && prov != "ollama") { config::use_provider(cfg, prov); }
        if !oauth::supported(prov) && prov != "claude" && cfg.api_key.len == 0 && prov != "local" && prov != "ollama" { ui::error(str("warning: no API key set for ", prov)); }
    }
    if name.len > 0 {
        guard name.len <= 128 else { ui::error("model name too long"); return; }
        cfg.model.clear(); cfg.model.append(name);
    }
    let saved = config::save_default(cfg);
    ui::info(str("model: ", config::provider_label(cfg), " · ", cfg.model, if saved { "  (saved as default for new sessions)" } else { "" }));
}

fn rewind(history: jc::Msg[>..]&, arg: const u8[:]) -> i32 {
    if arg.len == 0 {
        var out: u8[>..] = [];
        var n = 0;
        for m in history { guard is_prompt(m); n++; format(out, "  ", n, ". "); first_text(m, out, 80); out.push('\n'); }
        if n == 0 { out.append("(no messages)"); } else { out.append("/rewind N keeps messages 1..N and drops everything after"); }
        ui::info(out);
        return NONE;
    }
    if arg == "undo" {
        guard rewound.len > 0 else { ui::error("nothing to undo"); return NONE; }
        var merged: jc::Msg[>..] = [];
        var i:      i64          = 0;
        for m in history { if i == rewound_at { for r in rewound { merged.push(copy(r)); } } merged.push(copy(m)); i++; }
        if i <= rewound_at { for r in rewound { merged.push(copy(r)); } }
        history.clear(); for m in merged { history.push(copy(m)); }
        let k = rewound.len;
        rewound.clear();
        ui::info(str("restored ", k, " messages"));
        return RELOAD_VIEW;
    }
    let n, ok = parse_int(arg);
    let total = count_prompts(history);
    guard ok && n >= 1 && n <= total else { ui::error(str("usage: /rewind N with N in 1..", total)); return NONE; }
    guard n < total else { ui::info("already at the latest message"); return NONE; }
    var keep: jc::Msg[>..] = [];
    var drop: jc::Msg[>..] = [];
    var seen = 0;
    for m in history {
        if is_prompt(m) { seen++; }
        if seen <= n { keep.push(copy(m)); } else { drop.push(copy(m)); }
    }
    history.clear(); for m in keep { history.push(copy(m)); }
    rewound.clear(); for m in drop { rewound.push(copy(m)); }
    rewound_at = keep.len;
    ui::info(str("rewound to message ", n, " (", rewound.len, " messages removed, /rewind undo restores)"));
    proof::carry_for.clear();   // a check held back for a removed task is no longer owed
    return RELOAD_VIEW;
}

fn sessions_list(cfg: const jc::Config&) {
    var l: u8[>..] = []; session::list(cfg, l);
    guard l.len > 0 else { ui::info("(no saved sessions)"); return; }
    var bms: Bm[>..] = []; load_bookmarks(cfg, bms);
    var out: u8[>..] = [];
    each_split(l, '\n') {
        guard it.len > 0;
        let id, rest, _h = split_once(it, '\t');
        var tag: u8[>..] = [];
        for b in bms {
            guard b.id == id;
            if b.name.len > 0 { tag.append(str(" \"", b.name, "\"")); }
            if b.saved { tag.append(" [saved"); if b.label.len > 0 { tag.append(str(": ", b.label)); } tag.push(']'); }
        }
        out.append(str(if id == cfg.session_id { "* " } else { "  " }, id, tag, "  ", rest, "\n"));
    };
    out.append("/resume <id> to continue one");
    ui::info(out);
}

fn compact(cfg: const jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&) -> i32 {
    guard history.len > 0 else { ui::info("nothing to compact"); return NONE; }
    ui::info("compacting...");
    let before = history.len;
    var err: u8[>..] = [];
    guard agent::compact(cfg, history, usage, err) else { ui::error(str("compact failed: ", err)); return NONE; }
    ui::info(str("compacted ", before, " messages into a summary"));
    return RELOAD_VIEW;
}

// line: the full input starting with '/'. May mutate cfg (/model) and history (/clear, /rewind, /resume).
// prompt: filled for SEND and SIDE.
fn dispatch(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, line: const u8[:], prompt: u8[>..]&) -> i32 {
    let t = trim(line);
    let head, rest0, _sp = split_once(t, ' ');
    let cmd = alias_of(if head.len > 0 && head[0] == '/' { head[1..head.len] } else { head });
    let arg = trim(rest0);

    if cmd == "quit" || cmd == "exit" || cmd == "q" { return QUIT; }
    if cmd == "help" || cmd == "?" {
        var out: u8[>..] = [];
        if arg.len > 0 {
            let a = if arg[0] == '/' { arg[1..arg.len] } else { arg };
            var cd: u8[>..] = []; var cb: u8[>..] = [];
            let from = if is_builtin(a) { 0 } else { cmdx::find_from(cfg, a, cd, cb) };
            if from != 0 { ui::info(str("/", a, if from == cmdx::PROJECT { " (project)\n" } else { " (custom)\n" }, cd, "\n\n", cb)); return NONE; }
            guard long_help(alias_of(a), out) else { ui::error(str("unknown command: /", a)); return NONE; }
        } else { show_help(cfg, out); }
        ui::info(out); return NONE;
    }
    if cmd == "version" { ui::info(str("jgoose ", jc::VERSION, "")); return NONE; }
    if cmd == "id" { ui::info(str("session: ", cfg.session_id, "\nversion: jgoose ", jc::VERSION)); return NONE; }
    if cmd == "info" {
        var bms:  Bm[>..] = []; load_bookmarks(cfg, bms);
        var name: u8[>..] = [];
        for b in bms { if b.id == cfg.session_id && b.name.len > 0 { name.append(str(" \"", b.name, "\"")); } }
        var sp: u8[>..] = []; session::path_of(cfg, cfg.session_id, sp);
        ui::info(str("session:  ", cfg.session_id, name,
                     "\nfile:     ", sp, "\nmodel:    ", cfg.model, " (", config::provider_label(cfg), ")",
                     "\nmessages: ", history.len, " (", count_prompts(history), " prompts)",
                     "\ntokens:   ", usage.input_tokens, " in, ", usage.output_tokens, " out, ", usage.input_tokens + usage.output_tokens, " total"));
        return NONE;
    }
    if cmd == "context" {
        var blocks = 0; var chars = 0; var tu = 0; var tr = 0;
        for m in history { for b in m.blocks { blocks++; chars += b.text.len; if b.kind == jc::TOOL_USE { tu++; } else if b.kind == jc::TOOL_RESULT { tr++; } } }
        ui::info(str("provider: ", config::provider_label(cfg), " @ ", cfg.base_url, "\nmodel:    ", cfg.model, "\ncwd:      ", cfg.cwd,
                     "\nmessages: ", history.len, ", blocks: ", blocks, " (", tu, " tool calls, ", tr, " tool results)",
                     "\ncontext:  ~", chars, " chars (~", chars / 4, " tokens)",
                     "\nlast input tokens reported: ", usage.last_input_tokens));
        return NONE;
    }
    if cmd == "usage" {
        ui::info(str("session tokens: ", usage.input_tokens, " input, ", usage.output_tokens, " output, ", usage.input_tokens + usage.output_tokens, " total"));
        return NONE;
    }
    if cmd == "config" {
        var p: u8[>..] = []; p.append(cfg.home); p.append("/config.json");
        if arg == "init" {
            guard !::file_exists(p) else { ui::error(str("config already exists: ", p)); return NONE; }
            var out: u8[>..] = [];
            out.append("{\n  "); json::format_key(out, "provider"); json::format_string(out, config::provider_label(cfg));
            out.append(",\n  "); json::format_key(out, "model"); json::format_string(out, cfg.model);
            out.append(",\n  "); json::format_key(out, "base_url"); json::format_string(out, cfg.base_url);
            out.append(",\n  "); json::format_key(out, "max_tokens"); json::format_int(out, cfg.max_tokens);
            out.append("\n}\n");
            guard ::write_file_atomic(p, out) else { ui::error(str("cannot write ", p)); return NONE; }
            ui::info(str("created ", p)); return NONE;
        }
        if arg == "edit" {
            var ed: u8[>..] = []; if !::env("EDITOR", ed) || ed.len == 0 { ed.clear(); ed.append("$EDITOR"); }
            ui::info(str("config file: ", p, "\nopen it with: ", ed, " ", p, if ::file_exists(p) { "" } else { "\n(not created yet: /config init)" }));
            return NONE;
        }
        ui::info(str("provider:     ", config::provider_label(cfg), "\nmodel:        ", cfg.model, "\nbase_url:     ", cfg.base_url,
                     "\napi_key:      ", if cfg.provider == "claude" { "OAuth (Claude subscription; see /auth)" } else if oauth::supported(cfg.provider) { "OAuth (see /auth)" } else if cfg.api_key.len > 0 { "set" } else { "not set" },
                     "\nmax_tokens:   ", cfg.max_tokens, "\ncwd:          ", cfg.cwd, "\nhome:         ", cfg.home,
                     "\nauto_approve: ", cfg.auto_approve, "\nverbose:      ", cfg.verbose,
                     "\nconfig file:  ", p, if ::file_exists(p) { "" } else { " (not created: /config init)" }));
        return NONE;
    }
    if cmd == "model" {
        if arg.len == 0 { var out: u8[>..] = []; show_models(cfg, "", out); ui::info(out); }
        else if arg[0] == '?' { var out: u8[>..] = []; show_models(cfg, trim(arg[1..]), out); ui::info(out); }
        else { switch_model(cfg, arg); }
        return NONE;
    }
    if cmd == "login" || cmd == "logout" {
        var picked: u8[>..] = [];
        if arg.len == 0 && cmd == "login" {
            // Bare /login: choose the provider, then continue straight into its sign-in.
            let which = ui::choose("Sign in with", str("Claude subscription (Claude Code CLI)\nAzure OpenAI (device code)  - ", oauth::status("azure"), "\nCustom OAuth (device code)  - ", oauth::status("oauth")));
            guard which >= 0 else { ui::info("Login cancelled"); return NONE; }
            picked.append(if which == 0 { "claude" } else if which == 1 { "azure" } else { "oauth" });
        }
        else if arg.len == 0 && !oauth::supported(cfg.provider) && cfg.provider != "claude" {
            ui::info("/logout claude|azure|oauth (choose the provider to sign out of)");
            return NONE;
        }
        let name = if picked.len > 0 { picked[..] } else if arg.len > 0 { arg } else { cfg.provider[..] };
        if name == "claude" {
            if cmd == "logout" { oclaude::logout(); return NONE; }
            if oclaude::login() {
                if cfg.provider != "claude" { config::use_provider(cfg, "claude"); }
                if !config::save_default(cfg) { ui::error("Could not save Claude as default; using it for this session only"); }
                ui::info(str("Signed in: ", cfg.provider, " · ", cfg.model, " (use /model to change)"));
            }
            return NONE;
        }
        guard oauth::supported(name) else { ui::error(str("/", cmd, " claude|azure|oauth (see docs/oauth.md)")); return NONE; }
        if cmd == "logout" { oauth::logout(name); }
        else if oauth::login(name) {
            if cfg.provider != name { config::use_provider(cfg, name); }
            else { cfg.base_url.clear(); cfg.base_url.append(oauth::base(name)); }
            ui::info(str("Signed in: ", cfg.provider, " · ", cfg.model, " (use /model to change)"));
        }
        return NONE;
    }
    if cmd == "auth" {
        ui::info(str("anthropic:  ANTHROPIC_API_KEY ", if key_set("ANTHROPIC_API_KEY") { "set" } else { "not set" },
                     "\nopenai:     OPENAI_API_KEY ", if key_set("OPENAI_API_KEY") { "set" } else { "not set" },
                     "\nopenrouter: OPENROUTER_API_KEY ", if key_set("OPENROUTER_API_KEY") { "set" } else { "not set" },
                     "\nclaude:     ", oclaude::status(),
                     "\nazure:      ", oauth::status("azure"), "\noauth:      ", oauth::status("oauth"),
                     "\nactive:     ", config::provider_label(cfg), if cfg.provider == "claude" { " OAuth" } else if oauth::supported(cfg.provider) { " OAuth" } else if cfg.api_key.len > 0 { " key loaded" } else { " key missing" }));
        return NONE;
    }
    if cmd == "clear" {
        var msg: u8[>..] = []; msg.append("Started a new session.");
        if history.len > 0 { msg.append(str(" Return to the previous one with /resume ", cfg.session_id)); }
        history.clear(); rewound.clear(); new_session(cfg);
        ui::info(msg);
        return RELOAD_VIEW;
    }
    if cmd == "cls" { return CLEAR_VIEW; }
    if cmd == "rewind" { return rewind(history, arg); }
    if cmd == "sessions" || (cmd == "resume" && arg.len == 0) { sessions_list(cfg); return NONE; }
    if cmd == "resume" {
        guard arg.len <= 64 else { ui::error("session id too long"); return NONE; }
        var h: jc::Msg[>..] = []; var err: u8[>..] = [];
        guard session::resume(cfg, arg, h, err) else { ui::error(err); return NONE; }
        history.clear(); for m in h { history.push(copy(m)); }
        rewound.clear();
        cfg.session_id.clear(); cfg.session_id.append(arg);
        ui::info(str("resumed ", arg, " (", history.len, " messages)"));
        return RELOAD_VIEW;
    }
    if cmd == "save" || cmd == "unsave" || cmd == "rename" {
        var bms: Bm[>..] = []; load_bookmarks(cfg, bms);
        let i = bookmark_index(cfg, bms);
        if cmd == "save" {
            guard arg.len <= 256 else { ui::error("label too long"); return NONE; }
            bms[i].saved = true; bms[i].label.clear(); bms[i].label.append(arg);
        } else if cmd == "unsave" {
            guard bms[i].saved else { ui::info("this session is not bookmarked"); return NONE; }
            bms[i].saved = false; bms[i].label.clear();
        } else {
            guard arg.len > 0 else { ui::error("usage: /rename <session name>  or  /rename --clear"); return NONE; }
            guard arg.len <= 256 else { ui::error("name too long"); return NONE; }
            bms[i].name.clear(); if arg != "--clear" { bms[i].name.append(arg); }
        }
        guard save_bookmarks(cfg, bms) else { ui::error("cannot write bookmarks.json"); return NONE; }
        // make sure the session itself exists on disk so it can be resumed
        if cmd == "save" && history.len > 0 { guard agent::save_session(cfg, history) else { ui::error(str("cannot save session ", cfg.session_id)); return NONE; } }
        if cmd == "save" && arg.len > 0 { ui::info(str("saved ", cfg.session_id, " as \"", arg, "\"")); }
        else if cmd == "save" { ui::info(str("saved ", cfg.session_id)); }
        else if cmd == "unsave" { ui::info("bookmark removed"); }
        else if arg == "--clear" { ui::info("name cleared"); }
        else { ui::info(str("renamed session to \"", arg, "\"")); }
        return NONE;
    }
    if cmd == "todos" { var out: u8[>..] = []; tools::list_todos(out); ui::info(trim_end(out)); return NONE; }
    if cmd == "git" {
        guard arg.len == 0 || arg == "status" else { ui::error("usage: /git [status]"); return NONE; }
        var out: u8[>..] = [];
        let code = sys::run(str(gitinfo::cmd(cfg.cwd), gitinfo::STATUS, "--short --branch"), cfg.cwd, 10000, out);
        if code != 0 { gitinfo::why(cfg.cwd, out); ui::error(str("git failed (exit ", code, "): ", trim(out))); } else { ui::info(trim_end(out)); }
        return NONE;
    }
    if cmd == "init" { cmdp::init(prompt); return SEND; }
    if cmd == "memory" {
        var ps:  u8[>..] = []; amem::paths(cfg, ps);
        var g:   u8[>..] = []; amem::global_path(cfg, g);
        var out: u8[>..] = [];
        if ps.len == 0 { out.append("no instruction files loaded\n"); }
        else { out.append("instruction files in the system prompt:\n"); each_split(ps, '\n') { if it.len > 0 {
            var d: u8[>..] = []; ::read_file(it, d); out.append(str("  ", it, " (", d.len, " bytes)\n")); } }; }
        out.append(str("global memory: ", g, "\nadd a project note with: #<note>  (appends to ./JGOOSE.md)"));
        ui::info(out); return NONE;
    }
    if cmd == "permissions" {
        var al: u8[>..] = []; agent::allowed_list(al);
        let m = if cfg.mode == jc::MODE_PLAN { "plan (read-only)" } else if cfg.mode == jc::MODE_AUTO_EDIT { "auto-edit (edits auto, bash asks)" } else { "normal (asks before bash, edits, webfetch, websearch and reads outside the project)" };
        var out: u8[>..] = [];
        out.append(str("mode: ", m, "\nauto-approve (--yes): ", cfg.auto_approve, "\nallowed this session: "));
        if al.len == 0 { out.append("(none)"); } else { each_split(al, '\n') { if it.len > 0 { out.append(str(it, " ")); } }; }
        if arg == "reset" { agent::reset_allowed(); out.append("\nsession allow-list cleared"); }
        ui::info(out); return NONE;
    }
    if cmd == "plan-mode" {
        cfg.mode = if cfg.mode == jc::MODE_PLAN { jc::MODE_NORMAL } else { jc::MODE_PLAN };
        ui::info(if cfg.mode == jc::MODE_PLAN { "plan mode on: read-only, jgoose researches and presents a plan" } else { "plan mode off (normal mode)" });
        return NONE;
    }
    if cmd == "commit" { cmdp::commit(prompt); cmdp::user_text(arg, prompt); return SEND; }
    if cmd == "commit-push" { cmdp::commit_push(prompt); cmdp::user_text(arg, prompt); return SEND; }
    if cmd == "merge" { cmdp::merge(prompt); return SEND; }
    if cmd == "plan" { cmdp::plan(arg, prompt); return SEND; }
    if cmd == "improve" { cmdp::improve(arg, prompt); return SEND; }
    if cmd == "refactor" { cmdp::refactor(arg, prompt); return SEND; }
    if cmd == "shed" {
        var why: u8[>..] = [];
        guard shed::ready(cfg.cwd, arg, why) else { ui::error(why); return NONE; }
        shed::prompt(arg, prompt); return SEND;
    }
    if cmd == "orchestrate" {
        guard arg.len > 0 else { ui::error("usage: /orchestrate <task>"); return NONE; }
        cmdp::orchestrate(arg, prompt); return SEND;
    }
    if cmd == "copy" {
        var last: u8[>..] = [];
        for m in history {
            if m.role == jc::ASSISTANT {
                var t: u8[>..] = [];
                for b in m.blocks { if b.kind == jc::TEXT && b.text.len > 0 { if t.len > 0 { t.append("\n\n"); } t.append(b.text); } }
                if t.len > 0 { last.clear(); last.append(t); }
            }
        }
        guard last.len > 0 else { ui::error("nothing to copy yet"); return NONE; }
        if clip::copy(last) { ui::info(str("copied the last answer (", last.len, " characters)")); } else { ui::error("no clipboard available (pbcopy, wl-copy, xclip or xsel)"); }
        return NONE;
    }
    if cmd == "review" { cmdp::review(prompt); cmdp::user_text(arg, prompt); return SEND; }
    if cmd == "fix" { cmdp::fix(prompt); cmdp::user_text(arg, prompt); return SEND; }
    if cmd == "triage" { cmdp::triage(arg, prompt); return SEND; }
    if cmd == "btw" {
        guard arg.len > 0 else { ui::error("usage: /btw <question>"); return NONE; }
        prompt.append(arg); return SIDE;
    }
    if cmd == "compact" { return compact(cfg, history, usage); }
    if cmd == "export" {
        var w: u8[>..] = [];
        guard cmdx::export_file(cfg, history, arg, w) else { ui::error(str("cannot write ", w)); return NONE; }
        ui::info(str("exported ", history.len, " messages to ", w)); return NONE;
    }
    if cmd == "undo" {
        var out: u8[>..] = [];
        if arg == "list" { undo::list(cfg, out); ui::info(if out.len > 0 { trim_end(out) } else { "no checkpoints" }); return NONE; }
        guard arg.len == 0 else { ui::error("usage: /undo  or  /undo list"); return NONE; }
        if undo::undo(cfg, out) {
            ui::info(trim_end(out));
            // Tell the model on its next turn, so it does not assume its earlier edits are still there.
            agent::pending_note.append(str("<user-undo>\nThe user ran /undo. These files were restored to their state before the last change; re-read them before relying on earlier edits:\n", trim_end(out), "\n</user-undo>\n"));
        } else { ui::error(trim_end(out)); }
        return NONE;
    }
    if cmd == "cost" {
        var c: u8[>..] = []; format_flt(c, usage.cost_usd, 4);
        let win = pricing::context_window(cfg);
        var ctx: u8[>..] = [];
        if usage.last_input_tokens > 0 && win > 0 { ctx.append(str(usage.last_input_tokens, " / ", win, " tokens (", usage.last_input_tokens * 100 / win, "%)")); }
        else if usage.last_input_tokens > 0 { ctx.append(str(usage.last_input_tokens, " tokens (context window unknown)")); }
        else { ctx.append("no request yet"); }
        var bud: u8[>..] = []; router::budget_status(usage.cost_usd, bud);
        ui::info(str("cost:    $", c, "\ntokens:  ", usage.input_tokens, " in, ", usage.output_tokens, " out\ncontext: ", ctx, "\nmodel:   ", cfg.model, "\nbudget:  ", bud));
        return NONE;
    }
    if cmd == "fallback" {
        if arg.len == 0 { ui::info(str("fallback model: ", if cfg.fallback_model.len > 0 { cfg.fallback_model[..] } else { "(none)" })); return NONE; }
        guard arg.len <= 128 else { ui::error("model name too long"); return NONE; }
        cfg.fallback_model.clear();
        if arg != "off" && arg != "none" { cfg.fallback_model.append(arg); }
        let saved = config::save_fallback(cfg);
        ui::info(str(if cfg.fallback_model.len > 0 { str("fallback model: ", cfg.fallback_model) } else { str("fallback disabled") }, if saved { " (saved)" } else { " (could not save config.json)" }));
        return NONE;
    }
    if cmd == "mcp" {
        var out: u8[>..] = [];
        if arg == "trust" {
            if mcp::trust_project(cfg, out) { ui::info(trim_end(out)); } else { ui::error(trim_end(out)); }
            return NONE;
        }
        mcp::status(out);
        var un: u8[>..] = []; mcp::untrusted_notice(cfg, un);
        if un.len > 0 { out.push('\n'); out.append(un); }
        ui::info(trim_end(out)); return NONE;
    }
    if cmd == "thinking" {
        if arg.len == 0 { ui::info(str("thinking: ", if look::think_full { "full" } else { "short" }, " · /thinking short|full")); return NONE; }
        guard arg == "short" || arg == "full" else { ui::error("Use /thinking short or /thinking full."); return NONE; }
        look::think_full = arg == "full";
        tv::lc_dirty = true;   // rows already laid out hold the old summary
        if config::save_thinking(cfg) { ui::hint(str("Thinking: ", arg)); }
        else { ui::error("Thinking changed for this session only: cannot write config.json"); }
        return NONE;
    }
    if cmd == "ui" {
        if arg.len == 0 { var out: u8[>..] = []; look::show(out); ui::info(out); }
        else if arg == "light" || arg == "dark" {
            guard look::workspace != 0 else { ui::error("Light and dark need a workspace. Choose one first with /ui focus, /ui minimal or /ui swarm."); return NONE; }
            theme::light = arg == "light"; theme::chosen = true;
            tv::lc_dirty = true;   // rows already laid out hold the old colours
            if config::save_theme(cfg) { ui::hint(str("Appearance: ", arg)); }
            else { ui::error("Appearance changed for this session only: cannot write config.json"); }
        }
        else {
            let view = look::view_index(arg);
            if view < 0 { ui::error("Unknown workspace. Use /ui focus, /ui minimal or /ui swarm, or /ui light and /ui dark for the colours."); }
            else { look::apply(view); save_theme(cfg); }
        }
        return NONE;
    }
    if cmd == "sandbox" { return cmdsb::run(cfg, history, usage, cmd, arg, prompt); }
    if cmd == "signal" { return cmdsig::run(cfg, history, usage, cmd, arg, prompt); }
    if cmd == "audit" || cmd == "keys" { return cmdau::run(cfg, history, usage, cmd, arg, prompt); }
    if cmd == "budget" || cmd == "router" || cmd == "effort" || cmd == "local" { return cmdmd::run(cfg, history, usage, cmd, arg, prompt); }
    if cmd == "until" || cmd == "guard" || cmd == "rules" || cmd == "receipt" || cmd == "jobs" { return cmdtr::run(cfg, cmd, arg); }
    if cmd == "branch" || cmd == "try" || cmd == "compare" { return cmdbr::run(cfg, history, usage, cmd, arg, prompt); }
    if cmd == "hooks" {
        var out: u8[>..] = [];
        if arg == "trust" {
            if hooks::trust_project(cfg, out) { ui::info(trim_end(out)); } else { ui::error(trim_end(out)); }
            return NONE;
        }
        hooks::status(cfg, out); hooks::untrusted_notice(cfg, out); ui::info(trim_end(out)); return NONE;
    }
    block {
        var cd: u8[>..] = []; var cb: u8[>..] = [];
        guard cmdx::find_cmd(cfg, cmd, cd, cb) else { break; }
        cmdx::substitute(cb, arg, prompt);
        return SEND;
    }
    for u in UNAVAILABLE { if u == cmd { ui::error(str("/", cmd, " is not available in jgoose")); return NONE; } }
    ui::error(str("unknown command: ", t, " (try /help)"));
    return NONE;
}

// Appends "name\tshort description\n" for every command, for TUI autocomplete.
fn list(out: u8[>..]&) {
    var i = 0;
    while i < NAMES.len { out.push('/'); out.append(NAMES[i]); out.push('\t'); out.append(SHORT[i]); out.push('\n'); i++; }
}

fn is_builtin(name: const u8[:]) -> bool { for n in NAMES { if n == name { return true; } } return name == "q" || name == "?" || alias_of(name) != name; }

// Appends "/name\tdescription\n" for every custom command whose name is not a built-in, for TUI autocomplete.
// The description ends in " (custom)" for the user's own command and " (project)" for one the project brings.
fn list_custom(cfg: const jc::Config&, out: u8[>..]&) {
    var cl: u8[>..] = []; cmdx::list(cfg, cl);
    each_split(cl, '\n') { guard it.len > 0; let n, rest, _h = split_once(it, '\t'); guard !is_builtin(n);
        let origin, d, _g = split_once(rest, '\t');
        out.append(str("/", n, "\t", d, if origin == "project" { " (project)\n" } else { " (custom)\n" })); };
}
