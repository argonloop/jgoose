// Terminal output. OWNER: session-cli lane. Keep signatures stable.
namespace ui;
import std;
import os;

fn stream_text(s: const u8[:]) { ::write_stdout(s); ::flush_stdout(); }   // assistant text delta
fn stream_thinking(s: const u8[:]) { ::write_stdout(s); ::flush_stdout(); }
fn tool_start(name: const u8[:], input_json: const u8[:]) { print("\n[tool] ", name, " ", input_json); }
fn tool_end(name: const u8[:], output: const u8[:], is_error: bool) { print("[", if is_error { "error" } else { "ok" }, "] ", output.len, " bytes"); }
fn info(s: const u8[:]) { print(s); }
fn error(s: const u8[:]) { ::write_stderr(s); ::write_stderr("\n"); }
// Ask yes/no on the terminal. Returns true for yes.
fn confirm(q: const u8[:]) -> bool { ::write_stdout(q); ::write_stdout(" [y/N] "); ::flush_stdout(); var l: u8[>..] = []; guard ::read_line(l) else { return false; } return l == "y" || l == "Y" || l == "yes"; }
// Read one user prompt. Returns false at EOF.
fn prompt(out: u8[>..]&) -> bool { ::write_stdout("\n> "); ::flush_stdout(); return ::read_line(out); }
