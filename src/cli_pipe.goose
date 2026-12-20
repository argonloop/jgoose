// Piped stdin as context for `-p task` (e.g. `git diff | jgoose -p review`). OWNER: cli lane.
namespace clipipe;
import std;
import src.sys;

let MAX: i64 = 204800;

// Reads piped stdin (not a TTY) into out, at most MAX bytes. Waits up to first_ms for the first byte so an
// idle inherited pipe does not hang the run. Returns true when input was truncated.
fn read(out: u8[>..]&, first_ms: i32) -> bool {
    guard sys::isatty(0) == 0 else { return false; }
    var wait = first_ms;
    loop {
        let b = sys::read_byte(wait);
        if b < 0 { return false; }
        if out.len >= MAX { return true; }
        out.push(b as u8);
        wait = 30000;
    }
    return false;
}

// Appends the piped text to the task prompt as a fenced context block.
fn attach(prompt: u8[>..]&, piped: const u8[:], truncated: bool) {
    guard piped.len > 0 else { return; }
    prompt.append("\n\n<stdin>\n"); prompt.append(piped);
    if piped[piped.len - 1] != '\n' { prompt.push('\n'); }
    prompt.append("</stdin>");
    if truncated { prompt.append("\n(note: stdin was truncated to the first 200 KB)"); }
}
