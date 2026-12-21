// Layout of the chat window, chosen with /ui. Saved in config.json as "ui". Colours come from /themes.
namespace look;
import std;

let NAMES = ["classic", "airy", "compact", "cards", "focus"];
let ABOUT = ["The original look: a mark on every block and tinted rows, the default",
             "More space, fewer marks: your messages get a bar, answers are plain text",
             "One line per tool call and short output, the most history on screen",
             "Each tool call in its own frame, every speaker named",
             "Almost no frames, a narrow column like a document"];
let CLASSIC: i64 = 0;
let AIRY:    i64 = 1;
let COMPACT: i64 = 2;
let CARDS:   i64 = 3;
let FOCUS:   i64 = 4;

var cur: i64 = 0;

fn index(name: const u8[:]) -> i64 { for i in 0..NAMES.len { if NAMES[i] == name { return i; } } return -1; }

// Applies a /ui word ("default" means classic). Changes nothing and returns false on an unknown one.
fn choose(word: const u8[:]) -> bool {
    let w = trim(word);
    if w == "default" { cur = CLASSIC; return true; }
    let i = index(w);
    guard i >= 0 else { return false; }
    cur = i;
    return true;
}

// Picker rows, "name\tabout" each.
fn rows(out: u8[>..]&) { for i in 0..NAMES.len { if i > 0 { out.push('\n'); } out.append(str(NAMES[i], "\t", ABOUT[i])); } }

// Plain list with the current choice marked.
fn show(out: u8[>..]&) {
    out.append("chat layouts:");
    for i in 0..NAMES.len { out.append(str("\n  ", if i == cur { "* " } else { "  " }, NAMES[i], " - ", ABOUT[i])); }
    out.append("\nswitch with /ui <name>, for example /ui airy");
}

// Columns the text of a block starts at, and the widest a line of prose may be.
fn indent() -> i64 { return if cur == FOCUS { 4 } else if cur == CLASSIC { 0 } else { 2 }; }
fn text_width(width: i64) -> i64 { return if cur == FOCUS { min(width, 92) } else { width }; }
