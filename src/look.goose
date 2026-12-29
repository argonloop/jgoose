// /ui presets. Index zero preserves the renderer for pre-preset config files.
namespace look;
import std;
import src.theme;

let NAMES = ["classic", "airy", "compact", "cards", "focus"];
let CLASSIC: i64 = 0;
let AIRY:    i64 = 1;
let COMPACT: i64 = 2;
let CARDS:   i64 = 3;
let FOCUS:   i64 = 4;

var cur:        i64  = 0;
var think_full: bool = false;   // /thinking full: the whole reasoning in the flow, not a 3-sentence summary

fn index(name: const u8[:]) -> i64 { for i in 0..NAMES.len { if NAMES[i] == name { return i; } } return -1; }

let VIEWS = ["default", "focus", "minimal", "swarm"];
let LABELS = ["Focus", "Minimal", "Swarm"];
let DESCRIPTIONS = ["Quiet chat  ·  Expand tools as needed", "Compact chat  ·  Edits and tests on demand", "Parallel agents  ·  Live progress and tasks"];
let QUIET:   i64 = 1;
let MINIMAL: i64 = 2;
let SWARM:   i64 = 3;
var workspace: i64 = 0;

fn view_index(word: const u8[:]) -> i64 {
    for i in 1..VIEWS.len { if word == VIEWS[i] { return i; } }
    return -1;
}
fn apply(view: i64) {
    workspace = view;
    if !theme::chosen { theme::light = view != 0 && theme::term_light; }
    cur = if view == MINIMAL { COMPACT } else { AIRY };
    theme::color = theme::index_color(if view == QUIET { "mint" } else if view == MINIMAL { "mist" } else { "lavender" });
    theme::shape = theme::index_shape(if view == QUIET { "rattle-pulse" } else if view == MINIMAL { "waverows" } else { "helix" });
}
fn rows(out: u8[>..]&) {
    for i in 0..LABELS.len {
        if i > 0 { out.push('\n'); }
        out.append(str(LABELS[i], "\t", DESCRIPTIONS[i]));
    }
}
fn show(out: u8[>..]&) {
    out.append("/ui  focus | minimal | swarm");
    for i in 0..LABELS.len { out.append(str("\n  ", if workspace == i + 1 { "* " } else { "  " }, LABELS[i], "  ", DESCRIPTIONS[i])); }
}
fn style() -> i64 { return if workspace == 0 { cur } else if workspace == MINIMAL { COMPACT } else { AIRY }; }
fn indent() -> i64 { return if style() == FOCUS { 4 } else if style() == CLASSIC { 0 } else { 2 }; }
fn text_width(width: i64) -> i64 {
    if workspace == QUIET { return min(width - 2, 96); }
    if workspace != 0 { return min(width, 96); }   // long lines are hard to read in a wide window
    return if style() == FOCUS { min(width, 92) } else { width };
}
