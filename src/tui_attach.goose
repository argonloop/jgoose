// Builds user messages from typed input: @file text attachments, @image attachments (jc::IMAGE),
// and clipboard images pasted as "[Image #N]". Used by the TUI, the plain REPL and headless mode.
// OWNER: tui-window lane.
namespace att;
import std;
import os;
import base64;
import src.types;
import src.sys;

let MAX_ATTACH: i64 = 100000;
let MAX_IMAGE:  i64 = 5 * 1024 * 1024;

var clip_paths: u8[>..];   // pasted image temp files, each followed by '\n'; "[Image #N]" is entry N
var nclip:      i64 = 0;

fn lower_ext(p: const u8[:], out: u8[>..]&) {
    var i = p.len - 1;
    while i >= 0 && p[i] != '.' && p[i] != '/' { i--; }
    guard i >= 0 && p[i] == '.';
    let from = out.len; out.append(p[i + 1..]); to_lower(out[from..]);
}

// Media type for an image path by extension, "" if not an image.
fn media_type(p: const u8[:]) -> const u8[:] {
    var e: u8[>..] = []; lower_ext(p, e);
    if e == "png" { return "image/png"; }
    if e == "jpg" || e == "jpeg" { return "image/jpeg"; }
    if e == "gif" { return "image/gif"; }
    if e == "webp" { return "image/webp"; }
    return "";
}

fn resolve(cfg: const jc::Config&, p: const u8[:], out: u8[>..]&) {
    if p[0] == '/' { out.append(p); } else { out.append(cfg.cwd); out.push('/'); out.append(p); }
}

// Appends an IMAGE block for path. Returns false (and appends a reason) if it is not usable.
fn image_block(path: const u8[:], blocks: jc::Block[>..]&, why: u8[>..]&) -> bool {
    let mt = media_type(path);
    guard mt.len > 0 else { why.append(str(path, ": not an image")); return false; }
    var data: u8[>..] = [];
    guard ::read_file(path, data) else { why.append(str(path, ": cannot read")); return false; }
    guard data.len <= MAX_IMAGE else { why.append(str(path, ": image larger than 5MB")); return false; }
    var b64: u8[>..] = []; base64::encode(b64, data);
    blocks.push(jc::Block { kind: jc::IMAGE, is_error: false, id: path, name: mt, text: copy(b64) });
    return true;
}

// Registers a pasted image file; returns its tag "[Image #N]".
fn add_clip(path: const u8[:]) -> u8[>..] {
    nclip++; clip_paths.append(path); clip_paths.push('\n');
    return str("[Image #", nclip, "]");
}

// Ctrl+V: saves the clipboard image (if any) to a temp file. Returns the tag, or "" if none.
// macOS: pngpaste or osascript. Linux: wl-paste (Wayland) or xclip (X11).
fn paste_clipboard(cfg: const jc::Config&) -> u8[>..] {
    let path = str("/tmp/jgoose-clip-", ::time_ns(), ".png");
    var o: u8[>..] = [];
    var code = sys::run(str("command -v pngpaste >/dev/null && pngpaste '", path, "'"), cfg.cwd, 10000, o);
    if code != 0 || !::file_exists(path) {
        o.clear();
        let script = str("if command -v osascript >/dev/null; then osascript -e 'set f to open for access POSIX file \"", path, "\" with write permission' ",
                         "-e 'write (the clipboard as «class PNGf») to f' -e 'close access f'; ",
                         "elif command -v wl-paste >/dev/null; then wl-paste --type image/png > '", path, "'; ",
                         "else xclip -selection clipboard -t image/png -o > '", path, "'; fi");
        code = sys::run(script, cfg.cwd, 10000, o);
    }
    var data: u8[>..] = [];
    guard code == 0 && ::read_file(path, data) && data.len > 0 else { ::delete_file(path); return []; }
    return add_clip(path);
}

// Builds the user message for `text`: one TEXT block (text plus <file> blocks for @text-files),
// then an IMAGE block per @image path and per "[Image #N]" tag. Problems go to `notes`.
fn build(cfg: const jc::Config&, text: const u8[:], notes: u8[>..]&) -> jc::Msg { return build_with(cfg, text, "", notes); }

// build() with `ctx` sent right after the typed text. ctx is data the user did not write (piped stdin): it is never
// scanned, so an @path in it attaches nothing.
fn build_with(cfg: const jc::Config&, text: const u8[:], ctx: const u8[:], notes: u8[>..]&) -> jc::Msg {
    var body: u8[>..]        = []; body.append(text); body.append(ctx);
    var imgs: jc::Block[>..] = [];
    var seen: u8[>..]        = [];
    var i = 0;
    while i < text.len {
        let at_start = i == 0 || text[i - 1] == ' ' || text[i - 1] == '\n';
        if text[i] == '@' && at_start {
            var j = i + 1;
            while j < text.len && text[j] != ' ' && text[j] != '\n' { j++; }
            var p = text[i + 1..j];
            while p.len > 0 && (p[p.len - 1] == ',' || p[p.len - 1] == '.' || p[p.len - 1] == ')' || p[p.len - 1] == '?') { p = p[..p.len - 1]; }
            if p.len > 0 && find(seen, str("\n", p, "\n")) < 0 {
                var full: u8[>..] = []; resolve(cfg, p, full);
                if ::file_exists(full) {
                    seen.append(str("\n", p, "\n"));
                    if media_type(p).len > 0 {
                        var why: u8[>..] = [];
                        if !image_block(full, imgs, why) { notes.append(why); notes.push('\n'); }
                    } else {
                        var fb: u8[>..] = [];
                        if ::read_file(full, fb) {
                            var tr = false;
                            if fb.len > MAX_ATTACH { fb.resize(MAX_ATTACH); tr = true; }
                            body.append(str("\n\n<file path=\"", p, "\">\n", fb));
                            if tr { body.append("\n... (truncated at 100KB)"); }
                            body.append("\n</file>");
                        }
                    }
                }
            }
            i = j; continue;
        }
        if starts_with(text[i..], "[Image #") {
            let rest = text[i + 8..];
            let close = find(rest, "]");
            let n, ok = parse_int(rest[..max(close, 0)]);
            if close > 0 && ok && n >= 1 && n <= nclip {
                var k = 1;
                each_split(clip_paths, '\n') {
                    if k == n && it.len > 0 { var why: u8[>..] = []; if !image_block(it, imgs, why) { notes.append(why); notes.push('\n'); } }
                    k++;
                };
                i += 8 + close + 1; continue;
            }
        }
        i++;
    }
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: copy(body) });
    for b in imgs { bs.push(copy(b)); }
    return jc::Msg { role: jc::USER, blocks: copy(bs) };
}
