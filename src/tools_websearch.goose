// websearch tool: DuckDuckGo HTML endpoint. OWNER: agent-tools lane.
namespace websearch;
import std;
import json;
import src.sys;

fn hexv(c: u8) -> i32 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return c - 'a' + 10; }
    if c >= 'A' && c <= 'F' { return c - 'A' + 10; }
    return -1;
}

fn url_encode(s: const u8[:], out: u8[>..]&) {
    let hx = "0123456789ABCDEF";
    for c in s {
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~' { out.push(c); }
        else if c == ' ' { out.push('+'); }
        else { out.push('%'); out.push(hx[(c >> 4) as i64]); out.push(hx[(c & 15) as i64]); }
    }
}

fn url_decode(s: const u8[:], out: u8[>..]&) {
    var i = 0;
    while i < s.len {
        let c = s[i];
        if c == '%' && i + 2 < s.len + 0 && hexv(s[i + 1]) >= 0 && hexv(s[i + 2]) >= 0 {
            out.push((hexv(s[i + 1]) * 16 + hexv(s[i + 2])) as u8); i += 3; continue;
        }
        out.push(if c == '+' { ' ' } else { c }); i++;
    }
}

// Strips tags and decodes common entities, squeezing whitespace.
fn clean(h: const u8[:], out: u8[>..]&) {
    var i = 0; var sp = false;
    while i < h.len {
        let c = h[i];
        if c == '<' { let k = find(h[i..], ">"); i = if k < 0 { h.len } else { i + k + 1 }; continue; }
        if c == ' ' || c == '\n' || c == '\t' || c == '\r' { sp = true; i++; continue; }
        if sp && out.len > 0 { out.push(' '); }
        sp = false;
        if c == '&' {
            var done = false;
            for pair in [["&amp;", "&"], ["&lt;", "<"], ["&gt;", ">"], ["&quot;", "\""], ["&#39;", "'"], ["&#x27;", "'"], ["&nbsp;", " "]] {
                if !done && i + pair[0].len <= h.len && h[i .. i + pair[0].len] == pair[0] { out.append(pair[1]); i += pair[0].len; done = true; }
            }
            if done { continue; }
        }
        out.push(c); i++;
    }
}

// Result link -> real URL (decodes //duckduckgo.com/l/?uddg=... redirects).
fn real_url(href: const u8[:], out: u8[>..]&) {
    var h: u8[>..] = []; clean(href, h);
    let k = find(h, "uddg=");
    if k >= 0 {
        var rest = h[k + 5 ..];
        let amp = find(rest, "&");
        if amp >= 0 { rest = rest[..amp]; }
        url_decode(rest, out); return;
    }
    if starts_with(h, "//") { out.append("https:"); }
    out.append(h);
}

// Parses DuckDuckGo HTML results. Returns the count.
fn parse(html: const u8[:], max: i64, out: u8[>..]&) -> i64 {
    var n: i64 = 0;
    var pos: i64 = 0;
    while n < max {
        let a = find(html[pos..], "class=\"result__a\"");
        if a < 0 { break; }
        let start = pos + a;
        // the <a ...> tag containing the class
        var tag_s = start; while tag_s > 0 && html[tag_s] != '<' { tag_s--; }
        let gt = find(html[start..], ">"); if gt < 0 { break; }
        let tag = html[tag_s .. start + gt];
        let te = find(html[start + gt ..], "</a>"); if te < 0 { break; }
        let title_html = html[start + gt + 1 .. start + gt + te];
        pos = start + gt + te;
        var href: u8[>..] = [];
        let hk = find(tag, "href=\"");
        if hk >= 0 { let he = find(tag[hk + 6 ..], "\""); if he >= 0 { href.append(tag[hk + 6 .. hk + 6 + he]); } }
        if find(href, "duckduckgo.com/y.js") >= 0 { continue; }   // ads
        var snippet: u8[>..] = [];
        let nxt = find(html[pos..], "class=\"result__a\"");
        let region = if nxt < 0 { html[pos..] } else { html[pos .. pos + nxt] };
        let sk = find(region, "class=\"result__snippet\"");
        if sk >= 0 {
            let sg = find(region[sk..], ">");
            let se = find(region[sk..], "</a>");
            if sg >= 0 && se > sg { clean(region[sk + sg + 1 .. sk + se], snippet); }
        }
        n++;
        var t: u8[>..] = []; clean(title_html, t);
        var u: u8[>..] = []; real_url(href, u);
        out.append(str(n, ". ", t, "\n   ", u, "\n"));
        if snippet.len > 0 { out.append(str("   ", snippet, "\n")); }
    }
    return n;
}

fn run(root: json::Node?, out: u8[>..]&) -> bool {
    let q, ok = json::as_string(json::member(root, "query"));
    if !ok || trim(q).len == 0 { out.append("missing 'query'"); return false; }
    var max, hm = json::as_i64(json::member(root, "max_results"));
    if !hm || max <= 0 { max = 8; }
    if max > 20 { max = 20; }
    var body: u8[>..] = []; body.append("q="); url_encode(q, body);
    var html: u8[>..] = [];
    let status = sys::http("POST", "https://html.duckduckgo.com/html/",
        "User-Agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36\nContent-Type: application/x-www-form-urlencoded\nAccept: text/html",
        body, 30, html);
    if status < 200 || status >= 400 {
        out.append(str("search failed (status ", status, ")")); return false;
    }
    let n = parse(html, max, out);
    if n == 0 && find(html, "anomaly-modal") >= 0 {
        out.append("search blocked: DuckDuckGo answered with a bot challenge (try again later)"); return false;
    }
    if n == 0 { out.append(str("no results for: ", q)); }
    return true;
}
