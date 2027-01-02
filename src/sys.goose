// Bindings to native/shim.h. Everything platform-specific goes through here.
namespace sys;

extern fn http(method: const u8[:], url: const u8[:], headers: const u8[:], body: const u8[:], timeout_s: i32, out: u8[>..]&) -> i32 = "jc_http";
extern fn http_get1(url: const u8[:], headers: const u8[:], timeout_s: i32, out: u8[>..]&, redirect: u8[>..]&) -> i32 = "jc_http_get1";  // one GET; a redirect is reported, not followed
extern fn url_origin(url: const u8[:], out: u8[>..]&) -> i32 = "jc_url_origin";  // "scheme://host[:port]" libcurl would connect to; 0 if none
extern fn stream_open(url: const u8[:], headers: const u8[:], body: const u8[:]) -> i32 = "jc_stream_open";
extern fn stream_poll(h: i32, wait_ms: i32, out: u8[>..]&) -> i32 = "jc_stream_poll";
extern fn stream_status(h: i32) -> i32 = "jc_stream_status";
extern fn stream_retry_after(h: i32) -> i32 = "jc_stream_retry_after";   // seconds from a Retry-After header, 0 if none
extern fn stream_close(h: i32) = "jc_stream_close";
extern fn tls_info(out: u8[>..]&) = "jc_tls_info";
extern fn tls_curl_config(url: const u8[:], out: u8[>..]&) -> i32 = "jc_tls_curl_config"; // PQ policy as curl -K lines; -1 + reason if refused          // TLS library + post-quantum policy, for --tls-info
extern fn run(cmd: const u8[:], cwd: const u8[:], timeout_ms: i64, out: u8[>..]&) -> i32 = "jc_run";
// The same in steps, for a caller that redraws meanwhile: run_start (0 = started), run_step until it returns 0, run_end (exit code).
extern fn run_start(cmd: const u8[:], cwd: const u8[:], timeout_ms: i64, out: u8[>..]&) -> i32 = "jc_run_start";
extern fn run_step(wait_ms: i32, out: u8[>..]&) -> i32 = "jc_run_step";
extern fn run_kill() = "jc_run_abort";   // the user cancelled: kills the running command, then call run_end
extern fn run_end(out: u8[>..]&) -> i32 = "jc_run_end";
extern fn run_cancelled() -> i32 = "jc_run_cancelled";  // 1 if the user cancelled the last run() command
// Set by a tool when the user pressed Esc / Ctrl+C while it ran. agent::run_turn resets and reads it; tool output
// is never searched for a marker, because files and commands can contain any text.
var tool_cancelled = false;
extern fn getcwd(out: u8[>..]&) = "jc_getcwd";
extern fn isatty(fd: i32) -> i32 = "jc_isatty";

// Terminal, for the TUI.
extern fn term_raw(enable: i32) -> i32 = "jc_term_raw";        // 1 enter raw mode, 0 restore
extern fn term_size() -> i32 = "jc_term_size";                 // rows * 65536 + cols
extern fn read_byte(timeout_ms: i32) -> i32 = "jc_read_byte";  // byte, -1 timeout, -2 EOF
extern fn paste_open(on: i32) = "jc_paste_open";               // 1 while a paste is partly read: its bytes are not keys
extern fn term_write(s: const u8[:]) = "jc_term_write";        // unbuffered write to fd 1

// Child processes with pipes (MCP stdio servers, parallel subagents).
extern fn proc_open(cmd: const u8[:], cwd: const u8[:], merge_stderr: i32) -> i32 = "jc_proc_open";  // handle or -1
extern fn proc_write(h: i32, data: const u8[:]) -> i32 = "jc_proc_write";       // 0 ok, -1 error
extern fn proc_write_within(h: i32, data: const u8[:], timeout_ms: i64) -> i32 = "jc_proc_write_within";   // 0 ok, -1 error, -2 timed out
extern fn proc_close_stdin(h: i32) = "jc_proc_close_stdin";
extern fn proc_read(h: i32, wait_ms: i32, out: u8[>..]&) -> i32 = "jc_proc_read"; // 1 running, 0 exited+drained, -1 bad
extern fn proc_exit_code(h: i32) -> i32 = "jc_proc_exit_code";
extern fn proc_kill(h: i32) = "jc_proc_kill";
extern fn proc_term(h: i32) = "jc_proc_term";
extern fn proc_close(h: i32) = "jc_proc_close";
extern fn sandbox_set(spec: const u8[:], hint: const u8[:]) = "jc_sandbox_set"; // NUL-separated jc_run prefix argv; empty spec blocks with hint, or disables with empty hint
extern fn is_macos() -> i32 = "jc_is_macos";
// A child gets no provider API key, except between env_keys(1) or (2) and (0). 1: in its environment. 2: on a descriptor
// that JGOOSE_KEY_FD names in its environment, which only another jgoose reads (native/shim.h, jc_keys_start).
extern fn env_keys(on: i32) = "jc_env_keys";
// run(), proc_open() and system() for another jgoose: it gets the keys on that descriptor, so that they are never in
// the environment it starts with, where other programs of the user could read them.
fn run_keys(cmd: const u8[:], cwd: const u8[:], timeout_ms: i64, out: u8[>..]&) -> i32 {
    env_keys(2);
    let code = run(cmd, cwd, timeout_ms, out);
    env_keys(0);
    return code;
}
// run() for a command the user typed: the user's own command, with the provider API keys in its environment.
fn run_user(cmd: const u8[:], cwd: const u8[:], timeout_ms: i64, out: u8[>..]&) -> i32 {
    env_keys(1);
    let code = run(cmd, cwd, timeout_ms, out);
    env_keys(0);
    return code;
}
fn proc_open_keys(cmd: const u8[:], cwd: const u8[:], merge_stderr: i32) -> i32 {
    env_keys(2);
    let h = proc_open(cmd, cwd, merge_stderr);
    env_keys(0);
    return h;
}
extern fn setenv(name: const u8[:], val: const u8[:]) -> i32 = "jc_setenv";     // "" val unsets
extern fn spawn_detached(cmd: const u8[:], cwd: const u8[:], log: const u8[:]) -> i32 = "jc_spawn_detached";  // own session, output appended to log, keys as for run_keys; pid or -1
extern fn lock_file_own(path: const u8[:]) -> i32 = "jc_lock_file_own";  // like lock_file, not inherited by children; -1 held by someone, -2 cannot open
extern fn lock_file(path: const u8[:]) -> i32 = "jc_lock_file";  // fd holding an exclusive lock, -1 if someone has it
extern fn getpid() -> i32 = "jc_getpid";
extern fn file_mode(path: const u8[:]) -> i32 = "jc_file_mode";   // permission bits, -1 if it cannot be read
extern fn append_private(path: const u8[:], text: const u8[:]) -> i32 = "jc_append_private";   // file created 0600
extern fn can_write(path: const u8[:]) -> i32 = "jc_can_write";   // 1 if this user may write to it (a socket: connect to it)
// git for the repository of the directory it runs in, whatever repository the environment names (git hooks set these).
let GIT = "env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY GIT_NO_LAZY_FETCH=1 GIT_LFS_SKIP_DOWNLOAD_ERRORS=1 git";   // and it never fetches a missing object by itself (git 2.44 on): that runs the transport programs of the repository's config. Nor does a checkout stop at a git-lfs file that is not here (gitinfo::SAFE)
extern fn fd_close(fd: i32) = "jc_fd_close";
extern fn fd_cloexec(fd: i32) = "jc_fd_cloexec";
extern fn kill_group(pid: i32) = "jc_kill_group";   // SIGTERM to a process group
extern fn self_exe(out: u8[>..]&) = "jc_self_exe";                            // absolute path of this binary
extern fn realpath_raw(path: const u8[:], out: u8[>..]&) -> i32 = "jc_realpath";
// Canonical absolute path with symlinks resolved; false if path does not exist.
fn realpath(path: const u8[:], out: u8[>..]&) -> bool { return realpath_raw(path, out) != 0; }
extern fn system(cmd: const u8[:]) -> i32 = "jc_system";   // /bin/sh -c cmd, stdio inherited, no provider API keys; exit code or 128+signal
// system() for another jgoose (see run_keys).
fn system_keys(cmd: const u8[:]) -> i32 {
    env_keys(2);
    let code = system(cmd);
    env_keys(0);
    return code;
}
extern fn local_date(out: u8[>..]&) = "jc_local_date";      // "YYYY-MM-DD HH:MM TZ" without spawning date
extern fn uname_sm(out: u8[>..]&) = "jc_uname_sm";          // "Sysname Machine" without spawning uname
extern fn read_prefix(path: const u8[:], max: i64, out: u8[>..]&) -> i64 = "jc_read_prefix";  // first max bytes of a file; -1 if unopenable
extern fn write_swap(path: const u8[:], data: const u8[:]) -> i32 = "jc_write_swap";   // temp file + rename, no fsync; 1 ok, 0 failed
// Files below a folder, reached without following a symbolic link: rel is walked down from root one component
// at a time, so a folder swapped for a link after a path check is not followed. For the file tools and /undo.
// Results: 1 done, 0 no such file, -1 a symbolic link is on the way, -2 any other failure.
extern fn at_read(root: const u8[:], rel: const u8[:], out: u8[>..]&) -> i32 = "jc_at_read";                       // appends the whole file; on a failure, nothing
extern fn at_write(root: const u8[:], rel: const u8[:], data: const u8[:], mkdirs: i32) -> i32 = "jc_at_write";   // like write_file_atomic; mkdirs 1 creates missing folders
extern fn at_unlink(root: const u8[:], rel: const u8[:]) -> i32 = "jc_at_unlink";
// Reading a checked physical path without following a symbolic link (read, grep, glob, ls): the path is walked down
// from "/" one component at a time, and a folder is listed and its entries are opened through its descriptor.
// An open gives the descriptor (close it with fd_close), or -1 a symbolic link is on the way, -2 a file is there
// that cannot be opened, -3 nothing is there, -4 a folder is there that cannot be opened.
extern fn at_open(path: const u8[:]) -> i32 = "jc_at_open";                  // the file or folder at an absolute path
extern fn fd_open(dfd: i32, rel: const u8[:]) -> i32 = "jc_fd_open";         // the file or folder rel below the open folder dfd
extern fn fd_kind(fd: i32) -> i32 = "jc_fd_kind";                            // 2 a folder, 1 anything else
extern fn fd_read(fd: i32, max: i64, out: u8[>..]&) -> i64 = "jc_fd_read";   // appends at most max bytes (all if max < 0); bytes appended, -1 on an error
extern fn fd_list(dfd: i32, out: u8[>..]&) -> i32 = "jc_fd_list";            // one line per entry, sorted by name: d folder | l link | L link to a folder | f other, then the name; 1 done, 0 failed
// at_write for a tool: with programs 0 a file that is executable is not replaced (-5), and what is written is never executable.
extern fn at_write_guarded(root: const u8[:], rel: const u8[:], data: const u8[:], mkdirs: i32, programs: i32) -> i32 = "jc_at_write_guarded";
