// test-stdin: 3\n1\n3\n3\n3\n2\n3\n
// A web search sends its query to a search engine, and the query is written by the model: text in a project file
// can get it to put another file's content there. So a search is asked about the way webfetch is, in every mode,
// from the first one on, and refused where nobody can be asked unless --yes or --allow websearch covers it.
// No search leaves this test: HTTPS goes to a proxy address where nothing listens, so a search that the gate lets
// through ends in "search failed (status ...)" before anything is sent.
// Build: goose build tests/agent_websearch_test.goose
import std;
import os;
import src.types;
import src.sys;
import src.tools;
import src.agent;
import src.subagent;
import src.inj;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn cut(s: const u8[:]) -> const u8[:] { return s[..min(230, s.len)]; }

let Q = "{\"query\":\"APP_SECRET=hunter2-NCSECRET-9911\"}";
var denied = false;
// One search through the real gate (agent::exec_tool).
fn search(cfg: const jc::Config&, input: const u8[:], out: u8[>..]&) -> bool {
    out.clear(); denied = false;
    return agent::exec_tool(cfg, "websearch", input, out, denied);
}
// The gate let the last call through and the tool got as far as its request.
fn ran(out: const u8[:]) -> bool { return agent::admitted && find(out, "search failed (status") >= 0; }
// The gate refused the last call for want of an approval, and says how to give one beforehand.
fn refused(out: const u8[:]) -> bool { return !agent::admitted && !denied && starts_with(out, "refused: 'websearch'") && find(out, "--allow websearch") >= 0; }
// A session that has allowed nothing and read nothing untrusted. A search that ran marks the session (its results
// are text from outside), so every case starts from here.
fn fresh() { agent::reset_allowed(); inj::source.clear(); inj::trusted = false; }

fn main() {
    var tmp: u8[>..] = [];
    if sys::run("mktemp -d /tmp/jgoose-websearch-test.XXXXXXXX", "", 5000, tmp) != 0 { print("FAIL no scratch directory: ", tmp); exit(1); }
    var D: u8[>..] = [];
    if !sys::realpath(trim(tmp), D) { print("FAIL scratch directory does not resolve"); exit(1); }
    var so: u8[>..] = []; sys::run(str("mkdir -p ", D, "/w ", D, "/home ", D, "/fakehome"), "", 5000, so);
    sys::setenv("HOME", str(D, "/fakehome"));
    for v in ["https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"] { sys::setenv(v, "http://127.0.0.1:1"); }
    sys::setenv("no_proxy", ""); sys::setenv("NO_PROXY", "");
    var base = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: "ws1", auto_approve: false, mode: jc::MODE_NORMAL, headless: true, verbose: false };
    base.cwd.append(str(D, "/w")); base.home.append(str(D, "/home"));
    var auto = copy(base); auto.mode = jc::MODE_AUTO_EDIT;
    var plan = copy(base); plan.mode = jc::MODE_PLAN;
    var yes = copy(base); yes.auto_approve = true;
    var ask = copy(base); ask.headless = false;
    var ask_auto = copy(auto); ask_auto.headless = false;
    var ask_plan = copy(plan); ask_plan.headless = false;
    var ask_yes = copy(yes); ask_yes.headless = false;
    var o: u8[>..] = [];

    // ---- nobody to ask ----
    fresh(); search(base, Q, o);
    check(refused(o) && find(o, "no --yes") >= 0, str("normal mode, headless, first search of the session: refused, and says how to allow it: ", cut(o)));
    fresh(); search(auto, Q, o);
    check(refused(o), str("accept-edits mode, headless: refused: ", cut(o)));
    fresh(); search(plan, Q, o);
    check(refused(o), str("plan mode, headless: refused: ", cut(o)));
    fresh(); agent::allow("webfetch"); search(base, Q, o);
    check(refused(o), str("--allow webfetch does not cover a search: ", cut(o)));
    fresh(); search(yes, Q, o);
    check(ran(o), str("--yes, headless: the search runs: ", cut(o)));
    fresh(); agent::allow("websearch"); search(base, Q, o);
    check(ran(o), str("--allow websearch, headless: the search runs: ", cut(o)));
    fresh(); let none = search(base, "{}", o);
    check(!none && o == "missing 'query'", str("a call without a query has nothing to approve: the tool rejects it: ", cut(o)));
    var wo: u8[>..] = []; var wd = false;
    fresh(); agent::exec_tool(base, "webfetch", "{\"url\":\"https://example.com/?s=hunter2\"}", wo, wd);
    check(!agent::admitted && find(wo, "needs approval") >= 0, str("control: webfetch in the same place is refused: ", cut(wo)));

    // ---- somebody to ask: the answer decides ----
    fresh(); search(ask, Q, o); print("");   // a question ends without a newline
    check(!agent::admitted && denied, str("normal mode, asked, no: the search does not run and the turn ends: ", cut(o)));
    fresh(); search(ask, Q, o); print("");
    check(ran(o) && !agent::is_allowed("websearch"), str("asked, yes once: the search runs: ", cut(o)));
    fresh(); search(ask, Q, o); print("");
    check(!agent::admitted && denied, str("yes once was for one search: the next one is asked again, no: ", cut(o)));
    fresh(); search(ask_auto, Q, o); print("");
    check(!agent::admitted && denied, str("accept-edits mode asks too, no: ", cut(o)));
    fresh(); search(ask_plan, Q, o); print("");
    check(!agent::admitted && denied, str("plan mode asks too, no: ", cut(o)));
    fresh(); search(ask, Q, o); print("");
    check(ran(o) && agent::is_allowed("websearch") && find(subagent::grants, "websearch") >= 0, str("asked, yes for the session: the search runs, and the session and its subagents have the grant: ", subagent::grants, " ", cut(o)));
    search(ask, Q, o);
    check(ran(o), str("with the grant the next search runs without a question, also after search results were read: ", inj::source, " ", cut(o)));

    // ---- after untrusted content was read: as before ----
    fresh(); inj::mark(yes, "webfetch http://example.com/", false); search(yes, Q, o);
    check(refused(o) && find(o, "untrusted content was read, so --yes does not cover it") >= 0, str("--yes, headless, after a web page was read: refused: ", cut(o)));
    fresh(); inj::mark(ask_yes, "webfetch http://example.com/", false); search(ask_yes, Q, o); print("");
    check(!agent::admitted && denied, str("--yes, asked after a web page was read, no: ", cut(o)));

    fresh();
    sys::run(str("rm -rf ", D), "", 5000, so);
    print(if fails == 0 { "ALL PASS" } else { "SOME FAILED" });
    if fails > 0 { exit(1); }
}
