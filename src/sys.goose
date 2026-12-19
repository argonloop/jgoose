// Bindings to native/shim.h. Everything platform-specific goes through here.
namespace sys;

extern fn http(method: const u8[:], url: const u8[:], headers: const u8[:], body: const u8[:], timeout_s: i32, out: u8[>..]&) -> i32 = "jc_http";
extern fn stream_open(url: const u8[:], headers: const u8[:], body: const u8[:]) -> i32 = "jc_stream_open";
extern fn stream_poll(h: i32, wait_ms: i32, out: u8[>..]&) -> i32 = "jc_stream_poll";
extern fn stream_status(h: i32) -> i32 = "jc_stream_status";
extern fn stream_close(h: i32) = "jc_stream_close";
extern fn run(cmd: const u8[:], cwd: const u8[:], timeout_ms: i64, out: u8[>..]&) -> i32 = "jc_run";
extern fn getcwd(out: u8[>..]&) = "jc_getcwd";
extern fn isatty(fd: i32) -> i32 = "jc_isatty";

// Terminal, for the TUI.
extern fn term_raw(enable: i32) -> i32 = "jc_term_raw";        // 1 enter raw mode, 0 restore
extern fn term_size() -> i32 = "jc_term_size";                 // rows * 65536 + cols
extern fn read_byte(timeout_ms: i32) -> i32 = "jc_read_byte";  // byte, -1 timeout, -2 EOF
extern fn term_write(s: const u8[:]) = "jc_term_write";        // unbuffered write to fd 1
