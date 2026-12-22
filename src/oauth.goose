// RFC 8628 public clients. No app secrets, credential files or token-bearing redirects.
namespace oauth;
import std;
import os;
import json;
import src.sys;
import src.ui;
import src.oauth_sha256;

extern fn store(op: i32, account: const u8[:], value: u8[:]) -> i32 = "jc_oauth_store";
fn supported(p: const u8[:]) -> bool { return p == "azure" || p == "oauth"; }
fn claude(p: const u8[:]) -> bool { return p == "claude"; }
fn setting(key: const u8[:]) -> u8[>..] {
    var s: u8[>..] = []; ::env(key, s); return s;
}
fn label(s: const u8[:]) -> bool {
    for c in s {
        if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-') { return false; }
    }
    return s.len > 0 && s.len <= 63;
}
fn base(p: const u8[:]) -> u8[>..] {
    var s: u8[>..] = [];
    if p == "azure" {
        let resource = setting("JGOOSE_AZURE_RESOURCE");
        if label(resource) { format(s, "https://", resource, ".openai.azure.com/openai/v1"); }
    }
    else { ::env("JGOOSE_OAUTH_BASE_URL", s); }
    return s;
}
struct Profile { client: u8[varint], device: u8[varint], token: u8[varint], scope: u8[varint], api: u8[varint] }
fn profile(p: const u8[:]) -> Profile {
    if p == "azure" {
        let tenant = setting("JGOOSE_AZURE_TENANT");
        var prefix: u8[>..] = [];
        if label(tenant) { format(prefix, "https://login.microsoftonline.com/", tenant, "/oauth2/v2.0/"); }
        return Profile { setting("JGOOSE_AZURE_CLIENT_ID"), str(prefix, "devicecode"), str(prefix, "token"), "https://ai.azure.com/.default offline_access", base(p) };
    }
    return Profile { setting("JGOOSE_OAUTH_CLIENT_ID"), setting("JGOOSE_OAUTH_DEVICE_URL"), setting("JGOOSE_OAUTH_TOKEN_URL"), setting("JGOOSE_OAUTH_SCOPE"), base(p) };
}
fn printable(s: const u8[:]) -> bool {
    for c in s { if c < 33 || c > 126 || c == 124 { return false; } }
    return s.len > 0;
}
fn secure(s: const u8[:]) -> bool {
    return starts_with(s, "https://") && s.len > 8 && s[8] != '/' && printable(s) && find(s, "@") < 0 && find(s, "\\") < 0 && find(s, "#") < 0;
}
fn valid(p: const Profile&) -> bool {
    for c in p.scope { if c < 32 || c > 126 || c == 124 { return false; } }
    return printable(p.client) && secure(p.device) && secure(p.token) && secure(p.api) && p.api.len <= 256 && find(p.api, "?") < 0;
}
fn account(p: const Profile&) -> u8[>..] {
    var s: u8[>..] = []; format(s, p.client, "|", p.device, "|", p.token, "|", p.api, "|", p.scope); return s;
}
fn encode(s: const u8[:], out: u8[>..]&) {
    let hx = "0123456789ABCDEF";
    for c in s {
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~' { out.push(c); }
        else { out.push('%'); out.push(hx[(c >> 4) as i64]); out.push(hx[(c & 15) as i64]); }
    }
}
// The stream transport never follows redirects. Discard all transport/server error text.
fn post(url: const u8[:], body: const u8[:], out: u8[>..]&) -> i32 {
    let h = sys::stream_open(url, "Accept: application/json\nContent-Type: application/x-www-form-urlencoded\nUser-Agent: jgoose\n", body);
    guard h >= 0 else { return -1; }
    let end = ::time() + 25.0;
    var rc: i32 = 1;
    while rc == 1 && ::time() < end && out.len < 65536 && !ui::poll_cancel() { rc = sys::stream_poll(h, 100, out); }
    let status = sys::stream_status(h); sys::stream_close(h);
    return if rc == 0 && out.len <= 65536 { status } else { -1 };
}
fn read(p: const Profile&, data: u8[>..]&) -> i32 {
    data.resize(32768, 0);
    let n = store(0, account(p), data);
    if n > 0 { data.resize(n as i64); } else { data.clear(); }
    return n;
}
fn status(name: const u8[:]) -> const u8[:] {
    let p = profile(name);
    if !valid(p) { return "not configured"; }
    var data: u8[>..] = [];
    let n = read(p, data);
    if n < 0 { return "Keychain unavailable"; }
    if n == 0 { return "signed out"; }
    let t, pair, _ = split_once(data, '\n'); let expiry, ok = parse_int(t);
    let access, refresh, has = split_once(pair, '\n');
    if !ok || !has || !printable(access) { return "invalid credential"; }
    if expiry > 0 && expiry <= ::time() as i64 { return if refresh.len > 0 { "expired (refresh available)" } else { "expired" }; }
    return "signed in";
}
// Returns 1 for a token, 0 to keep polling, 2 to slow down, -1 for a terminal error.
fn decode(body: const u8[:], http: i32, previous: const u8[:], data: u8[>..]&) -> i32 {
    guard http == 200 || http == 400 else { return -1; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(body, doc, dec); guard root else { return -1; }
    let problem, _a = json::as_string(json::member(root, "error"));
    if problem == "authorization_pending" { return 0; }
    if problem == "slow_down" { return 2; }
    let kind, _k = json::as_string(json::member(root, "token_type"));
    if json::member(root, "token_type") && kind != "Bearer" && kind != "bearer" { return -1; }
    let access, _b = json::as_string(json::member(root, "access_token"));
    let refresh, _c = json::as_string(json::member(root, "refresh_token"));
    let ttl, ok = json::as_i64(json::member(root, "expires_in"));
    guard http == 200 && !json::member(root, "error") && problem.len == 0 && printable(access) && (refresh.len == 0 || printable(refresh)) else { return -1; }
    if json::member(root, "expires_in") && (!ok || ttl <= 0 || ttl > 315360000) { return -1; }
    format(data, if ok { (::time() as i64) + ttl } else { 0 }, "\n", access, "\n", if refresh.len > 0 { refresh } else { previous });
    return 1;
}
fn grant(p: const Profile&, field: const u8[:], code: const u8[:], data: u8[>..]&) -> i32 {
    var form: u8[>..] = []; form.append("client_id="); encode(p.client, form);
    if field == "refresh" { form.append("&grant_type=refresh_token&refresh_token="); }
    else { form.append("&grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code&device_code="); }
    encode(code, form);
    var reply: u8[>..] = []; let http = post(p.token, form, reply);
    let rc = decode(reply, http, if field == "refresh" { code } else { "" }, data);
    if rc == 1 && store(1, account(p), data) != 1 { return -2; }
    return rc;
}
fn authorize(name: const u8[:], url: const u8[:], headers: u8[>..]&, err: u8[>..]&) -> bool {
    let p = profile(name);
    guard supported(name) && valid(p) && url == p.api else { err.append("OAuth profile missing or base URL mismatch; see docs/oauth.md"); return false; }
    var data: u8[>..] = [];
    guard read(p, data) > 0 else { format(err, "No Keychain credential; use /login ", name); return false; }
    let t, pair, _ = split_once(data, '\n'); let expiry, ok = parse_int(t);
    let access, refresh, has = split_once(pair, '\n');
    guard ok && has && printable(access) else { err.append("Invalid OAuth credential; sign in again"); return false; }
    if expiry > 0 && expiry <= (::time() as i64) + 30 && refresh.len > 0 {
        var updated: u8[>..] = [];
        guard grant(p, "refresh", refresh, updated) == 1 else { err.append("OAuth refresh failed; sign in again"); return false; }
        let _t, fields, _ok = split_once(updated, '\n'); let fresh, _r, _has = split_once(fields, '\n');
        format(headers, "Authorization: Bearer ", fresh, "\n");
    } else {
        guard expiry == 0 || expiry > ::time() as i64 else { err.append("OAuth expired; sign in again"); return false; }
        format(headers, "Authorization: Bearer ", access, "\n");
    }
    return true;
}
fn login(name: const u8[:]) -> bool {
    let p = profile(name);
    guard valid(p) else { ui::error(if name == "azure" { "Configure JGOOSE_AZURE_* (see docs/oauth.md)" } else { "Configure JGOOSE_OAUTH_* (see docs/oauth.md)" }); return false; }
    guard sys::is_macos() == 1 else { ui::error("OAuth requires macOS Keychain"); return false; }
    var form: u8[>..] = []; form.append("client_id="); encode(p.client, form);
    if p.scope.len > 0 { form.append("&scope="); encode(p.scope, form); }
    var body: u8[>..] = [];
    guard post(p.device, form, body) == 200 else { ui::error("Device authorization failed; check client ID, device flow and TLS"); return false; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(body, doc, dec); guard root else { ui::error("Invalid device response"); return false; }
    let uri, _u = json::as_string(json::member(root, "verification_uri"));
    let code, _c = json::as_string(json::member(root, "user_code"));
    let device, _d = json::as_string(json::member(root, "device_code"));
    let ttl, _t = json::as_i64(json::member(root, "expires_in"));
    let interval, has = json::as_i64(json::member(root, "interval"));
    guard secure(uri) && printable(code) && code.len <= 64 && printable(device) && ttl > 0 && ttl <= 3600 && (!has || (interval > 0 && interval <= 300)) else { ui::error("Invalid device response"); return false; }
    var device_id: u8[>..] = []; device_id.append(device);
    ui::info(str("Open ", uri, " in your browser and enter ", code, " (Esc to cancel in TUI)"));
    var delay = if has { interval } else { 5 };
    let deadline = ::time() + ttl;
    while ::time() < deadline {
        let next = ::time() + delay;
        while ::time() < next && ::time() < deadline {
            if ui::poll_cancel() { ui::error("Login cancelled"); return false; }
            ::sleep_ms(100);
        }
        if ::time() >= deadline { break; }
        var data: u8[>..] = [];
        let rc = grant(p, "device", device_id, data);
        if rc == 1 { return true; }
        if rc == 2 { delay += 5; }
        if rc < 0 { ui::error(if rc == -2 { "Could not save OAuth credential in Keychain" } else { "Login denied, cancelled or failed" }); return false; }
    }
    ui::error("Device code expired"); return false;
}
fn logout(name: const u8[:]) {
    let p = profile(name); var empty: u8[>..] = [];
    guard valid(p) && store(2, account(p), empty) >= 0 else { ui::error("Check OAuth configuration and Keychain access"); return; }
    ui::info(str(name, ": signed out locally. Revoke access at the provider to invalidate tokens."));
}
