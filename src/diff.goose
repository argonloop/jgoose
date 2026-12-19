// Line diffs for edit/write tool output. OWNER: rich-render lane. Keep signatures stable.
namespace diff;
import std;

// Appends a compact unified diff of old -> new (with up to `context` lines of context, "@@" hunks,
// lines prefixed '+', '-', ' '), no ANSI. Used by tools to put the diff in their output.
fn unified(old: const u8[:], new: const u8[:], context: i64, out: u8[>..]&) {}

// Colorizes tool-output lines that look like a unified diff ('+' green, '-' red, '@@' cyan),
// truncating each to `width` columns. Appends lines ending in '\n'. Used by the TUI tool preview.
fn colorize(text: const u8[:], width: i64, out: u8[>..]&) { out.append(text); }
