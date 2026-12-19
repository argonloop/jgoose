// Markdown -> ANSI terminal lines. OWNER: rich-render lane. Keep signatures stable.
namespace md;
import std;

// Renders markdown `text` wrapped to `width` columns. Appends lines to out, each ending in '\n',
// with ANSI styling (no prefix/indent: the caller adds the transcript gutter).
// Must be safe on partial text (called repeatedly while streaming; unclosed ``` = still a code block).
fn render(text: const u8[:], width: i64, out: u8[>..]&) {
    each_split(text, '\n') { out.append(it); out.push('\n'); };
}
