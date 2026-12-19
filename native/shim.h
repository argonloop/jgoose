/* jcode-goose native shim: the parts Goose v1 stdlib lacks.
   HTTP (libcurl), subprocesses, cwd. Uses Goose generated types:
   sl_u8 (data,len) for const u8[:] and gs_rref + gs_bld_append for u8[>..]&. */
#ifndef JCODE_SHIM_H
#define JCODE_SHIM_H
#include <curl/curl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <sys/wait.h>
#include <sys/select.h>
#include <time.h>
#include <fcntl.h>
#include <termios.h>
#include <errno.h>

static char *jc_cstr(sl_u8 s) {
    char *p = (char *)malloc((size_t)s.len + 1);
    if (s.len) memcpy(p, s.data, (size_t)s.len);
    p[s.len] = 0;
    return p;
}

/* headers: newline-separated "Name: value" lines. */
static struct curl_slist *jc_headers(sl_u8 h) {
    struct curl_slist *list = NULL;
    int64_t start = 0;
    for (int64_t i = 0; i <= h.len; i++) {
        if (i == h.len || h.data[i] == '\n') {
            if (i > start) {
                char *line = (char *)malloc((size_t)(i - start) + 1);
                memcpy(line, h.data + start, (size_t)(i - start));
                line[i - start] = 0;
                list = curl_slist_append(list, line);
                free(line);
            }
            start = i + 1;
        }
    }
    return list;
}

static size_t jc_write_bld(char *ptr, size_t sz, size_t n, void *ud) {
    gs_bld_append(*(gs_rref *)ud, ptr, sz * n);
    return sz * n;
}

/* Blocking request. method "GET"/"POST". Appends body to out.
   Returns HTTP status, or -curlcode on transport error (message in out). */
static int32_t jc_http(sl_u8 method, sl_u8 url, sl_u8 headers, sl_u8 body, int32_t timeout_s, gs_rref out) {
    static int inited = 0;
    if (!inited) { curl_global_init(CURL_GLOBAL_DEFAULT); inited = 1; }
    CURL *c = curl_easy_init();
    if (!c) return -1;
    char *u = jc_cstr(url), *m = jc_cstr(method);
    struct curl_slist *hl = jc_headers(headers);
    curl_easy_setopt(c, CURLOPT_URL, u);
    curl_easy_setopt(c, CURLOPT_CUSTOMREQUEST, m);
    curl_easy_setopt(c, CURLOPT_HTTPHEADER, hl);
    curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
    if (timeout_s > 0) curl_easy_setopt(c, CURLOPT_TIMEOUT, (long)timeout_s);
    if (body.len > 0 || strcmp(m, "POST") == 0) {
        curl_easy_setopt(c, CURLOPT_POSTFIELDS, (const char *)body.data);
        curl_easy_setopt(c, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)body.len);
    }
    gs_rref o = out;
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, jc_write_bld);
    curl_easy_setopt(c, CURLOPT_WRITEDATA, &o);
    CURLcode rc = curl_easy_perform(c);
    long status = 0;
    if (rc != CURLE_OK) {
        const char *e = curl_easy_strerror(rc);
        gs_bld_append(out, e, strlen(e));
        status = -(long)rc;
    } else {
        curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &status);
    }
    curl_slist_free_all(hl);
    curl_easy_cleanup(c);
    free(u); free(m);
    return (int32_t)status;
}

/* Streaming request (for SSE): start, then poll repeatedly.
   jc_stream_poll appends whatever bytes arrived (waiting up to wait_ms) and
   returns 1 while running, 0 when finished OK, <0 on transport error.
   jc_stream_status gives the HTTP status; jc_stream_close frees. One slot table. */
#define JC_MAXSTREAMS 16
typedef struct { CURLM *m; CURL *c; struct curl_slist *hl; char *buf; size_t len, cap; int done; int err; char *body; } jc_stream;
static jc_stream jc_streams[JC_MAXSTREAMS];

static size_t jc_write_mem(char *ptr, size_t sz, size_t n, void *ud) {
    jc_stream *s = (jc_stream *)ud;
    size_t k = sz * n;
    if (s->len + k > s->cap) { s->cap = (s->len + k) * 2 + 4096; s->buf = (char *)realloc(s->buf, s->cap); }
    memcpy(s->buf + s->len, ptr, k); s->len += k;
    return k;
}

static int32_t jc_stream_open(sl_u8 url, sl_u8 headers, sl_u8 body) {
    static int inited = 0;
    if (!inited) { curl_global_init(CURL_GLOBAL_DEFAULT); inited = 1; }
    int slot = -1;
    for (int i = 0; i < JC_MAXSTREAMS; i++) if (!jc_streams[i].c) { slot = i; break; }
    if (slot < 0) return -1;
    jc_stream *s = &jc_streams[slot];
    memset(s, 0, sizeof *s);
    s->c = curl_easy_init();
    s->m = curl_multi_init();
    char *u = jc_cstr(url);
    s->body = jc_cstr(body);
    s->hl = jc_headers(headers);
    curl_easy_setopt(s->c, CURLOPT_URL, u);
    curl_easy_setopt(s->c, CURLOPT_HTTPHEADER, s->hl);
    curl_easy_setopt(s->c, CURLOPT_POSTFIELDS, s->body);
    curl_easy_setopt(s->c, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)body.len);
    curl_easy_setopt(s->c, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(s->c, CURLOPT_WRITEFUNCTION, jc_write_mem);
    curl_easy_setopt(s->c, CURLOPT_WRITEDATA, s);
    curl_multi_add_handle(s->m, s->c);
    free(u);
    return slot;
}

static int32_t jc_stream_poll(int32_t h, int32_t wait_ms, gs_rref out) {
    if (h < 0 || h >= JC_MAXSTREAMS || !jc_streams[h].c) return -1;
    jc_stream *s = &jc_streams[h];
    if (!s->done) {
        int running = 0;
        curl_multi_perform(s->m, &running);
        if (running && s->len == 0) { curl_multi_poll(s->m, NULL, 0, wait_ms, NULL); curl_multi_perform(s->m, &running); }
        if (!running) {
            int q; CURLMsg *msg;
            while ((msg = curl_multi_info_read(s->m, &q)))
                if (msg->msg == CURLMSG_DONE && msg->data.result != CURLE_OK) s->err = -(int)msg->data.result;
            s->done = 1;
        }
    }
    if (s->len) { gs_bld_append(out, s->buf, s->len); s->len = 0; }
    if (s->err && s->done) { const char *e = curl_easy_strerror((CURLcode)(-s->err)); gs_bld_append(out, e, strlen(e)); return s->err; }
    return s->done ? 0 : 1;
}

static int32_t jc_stream_status(int32_t h) {
    if (h < 0 || h >= JC_MAXSTREAMS || !jc_streams[h].c) return -1;
    long st = 0; curl_easy_getinfo(jc_streams[h].c, CURLINFO_RESPONSE_CODE, &st);
    return (int32_t)st;
}

static void jc_stream_close(int32_t h) {
    if (h < 0 || h >= JC_MAXSTREAMS || !jc_streams[h].c) return;
    jc_stream *s = &jc_streams[h];
    curl_multi_remove_handle(s->m, s->c);
    curl_easy_cleanup(s->c); curl_multi_cleanup(s->m);
    curl_slist_free_all(s->hl);
    free(s->buf); free(s->body);
    memset(s, 0, sizeof *s);
}

static int jc_raw_on = 0;
static volatile sig_atomic_t jc_run_sigint = 0;
static void jc_run_on_sigint(int sig) { (void)sig; jc_run_sigint = 1; }

/* Run `/bin/sh -c cmd` in cwd (empty = current), stdout+stderr merged into out.
   timeout_ms <= 0 means none. Returns exit code, 124 on timeout, -1 on spawn failure. */
static int32_t jc_run(sl_u8 cmd, sl_u8 cwd, int64_t timeout_ms, gs_rref out) {
    int fds[2];
    if (pipe(fds) != 0) return -1;
    char *c = jc_cstr(cmd), *d = jc_cstr(cwd);
    pid_t pid = fork();
    if (pid < 0) { free(c); free(d); close(fds[0]); close(fds[1]); return -1; }
    if (pid == 0) {
        setpgid(0, 0);
        dup2(fds[1], 1); dup2(fds[1], 2);
        close(fds[0]); close(fds[1]);
        int devnull = open("/dev/null", O_RDONLY); if (devnull >= 0) { dup2(devnull, 0); close(devnull); }
        if (d[0]) { if (chdir(d) != 0) _exit(127); }
        execl("/bin/sh", "sh", "-c", c, (char *)NULL);
        _exit(127);
    }
    close(fds[1]);
    free(c); free(d);
    struct timespec t0; clock_gettime(CLOCK_MONOTONIC, &t0);
    char buf[8192];
    int timed_out = 0, cancelled = 0;
    /* Ctrl+C (plain mode, SIGINT) or Esc / Ctrl+C (TUI raw mode, read from stdin) cancels the command, not jgoose. */
    jc_run_sigint = 0;
    void (*old_int)(int) = signal(SIGINT, jc_run_on_sigint);
    for (;;) {
        if (jc_run_sigint) { kill(-pid, SIGKILL); cancelled = 1; break; }
        if (jc_raw_on) {
            fd_set ks; FD_ZERO(&ks); FD_SET(0, &ks);
            struct timeval z = { 0, 0 };
            if (select(1, &ks, NULL, NULL, &z) > 0) {
                unsigned char k; if (read(0, &k, 1) == 1 && (k == 27 || k == 3)) { kill(-pid, SIGKILL); cancelled = 1; break; }
            }
        }
        fd_set rs; FD_ZERO(&rs); FD_SET(fds[0], &rs);
        struct timeval tv = { 0, 100000 };
        int r = select(fds[0] + 1, &rs, NULL, NULL, &tv);
        if (r > 0) {
            ssize_t n = read(fds[0], buf, sizeof buf);
            if (n <= 0) break;
            gs_bld_append(out, buf, (size_t)n);
        }
        if (timeout_ms > 0) {
            struct timespec t1; clock_gettime(CLOCK_MONOTONIC, &t1);
            int64_t el = (t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000;
            if (el > timeout_ms) { kill(-pid, SIGKILL); timed_out = 1; break; }
        }
    }
    close(fds[0]);
    signal(SIGINT, old_int);
    int status = 0;
    waitpid(pid, &status, 0);
    if (cancelled) { const char *m = "\n[cancelled by user]"; gs_bld_append(out, m, strlen(m)); return 130; }
    if (timed_out) return 124;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    return 128 + (WIFSIGNALED(status) ? WTERMSIG(status) : 0);
}

static void jc_getcwd(gs_rref out) {
    char buf[4096];
    if (getcwd(buf, sizeof buf)) gs_bld_append(out, buf, strlen(buf));
}

static int32_t jc_isatty(int32_t fd) { return isatty(fd); }


/* ---- Terminal (TUI) ---- */
#include <sys/ioctl.h>
static struct termios jc_saved_termios;
/* enable=1: raw mode (no echo, no canonical, no signals, no flow control); 0: restore. */
static void jc_term_restore_hard(void) {
    if (!jc_raw_on) return;
    static const char seq[] = "\x1b[?2004l\x1b[0m\x1b[0 q\x1b[?25h\x1b[?1049l";
    ssize_t w = write(1, seq, sizeof seq - 1); (void)w;
    tcsetattr(0, TCSANOW, &jc_saved_termios);
    jc_raw_on = 0;
}
static void jc_term_signal(int sig) { jc_term_restore_hard(); signal(sig, SIG_DFL); raise(sig); }
static int32_t jc_term_raw(int32_t enable) {
    static int hooks = 0;
    if (enable && !hooks) {
        hooks = 1;
        atexit(jc_term_restore_hard);
        signal(SIGTERM, jc_term_signal); signal(SIGHUP, jc_term_signal);
        signal(SIGABRT, jc_term_signal); signal(SIGSEGV, jc_term_signal);
    }
    if (enable && !jc_raw_on) {
        if (tcgetattr(0, &jc_saved_termios) != 0) return 0;
        struct termios t = jc_saved_termios;
        t.c_iflag &= ~(BRKINT | ICRNL | INPCK | ISTRIP | IXON);
        t.c_oflag &= ~(OPOST);
        t.c_cflag |= CS8;
        t.c_lflag &= ~(ECHO | ICANON | IEXTEN | ISIG);
        t.c_cc[VMIN] = 0; t.c_cc[VTIME] = 0;
        if (tcsetattr(0, TCSANOW, &t) != 0) return 0;
        jc_raw_on = 1;
    } else if (!enable && jc_raw_on) {
        tcsetattr(0, TCSANOW, &jc_saved_termios);
        jc_raw_on = 0;
    }
    return 1;
}
/* Terminal size; returns rows*65536+cols, or 24*65536+80 if unknown. */
static int32_t jc_term_size(void) {
    struct winsize w;
    if (ioctl(1, TIOCGWINSZ, &w) == 0 && w.ws_row > 0 && w.ws_col > 0) return (int32_t)w.ws_row * 65536 + w.ws_col;
    return 24 * 65536 + 80;
}
/* One byte from stdin, waiting up to timeout_ms (0 = poll, <0 = forever). -1 on timeout, -2 on EOF/error. */
static int32_t jc_read_byte(int32_t timeout_ms) {
    fd_set rs; FD_ZERO(&rs); FD_SET(0, &rs);
    struct timeval tv, *tvp = NULL;
    if (timeout_ms >= 0) { tv.tv_sec = timeout_ms / 1000; tv.tv_usec = (timeout_ms % 1000) * 1000; tvp = &tv; }
    int r = select(1, &rs, NULL, NULL, tvp);
    if (r == 0) return -1;
    if (r < 0) return -1;
    unsigned char c;
    ssize_t n = read(0, &c, 1);
    if (n == 1) return c;
    return -2;
}
/* Write bytes straight to fd 1, unbuffered (whole-frame writes). */
static void jc_term_write(sl_u8 s) {
    int64_t off = 0;
    while (off < s.len) { ssize_t n = write(1, s.data + off, (size_t)(s.len - off)); if (n <= 0) break; off += n; }
}

/* ---- Long-running child processes with stdin/stdout pipes (MCP stdio servers, parallel subagents) ---- */
#define JC_MAXPROCS 32
typedef struct { pid_t pid; int in_fd, out_fd; int exited; int code; } jc_proc;
static jc_proc jc_procs[JC_MAXPROCS];
/* Starts `/bin/sh -c cmd` in cwd. stderr: 1 = merged into stdout, 0 = /dev/null. Returns handle or -1. */
static int32_t jc_proc_open(sl_u8 cmd, sl_u8 cwd, int32_t merge_stderr) {
    int slot = -1;
    for (int i = 0; i < JC_MAXPROCS; i++) if (!jc_procs[i].pid) { slot = i; break; }
    if (slot < 0) return -1;
    int pin[2], pout[2];
    if (pipe(pin) != 0) return -1;
    if (pipe(pout) != 0) { close(pin[0]); close(pin[1]); return -1; }
    char *c = jc_cstr(cmd), *d = jc_cstr(cwd);
    pid_t pid = fork();
    if (pid < 0) { free(c); free(d); close(pin[0]); close(pin[1]); close(pout[0]); close(pout[1]); return -1; }
    if (pid == 0) {
        setpgid(0, 0);
        dup2(pin[0], 0); dup2(pout[1], 1);
        if (merge_stderr) dup2(pout[1], 2); else { int dn = open("/dev/null", O_WRONLY); if (dn >= 0) { dup2(dn, 2); close(dn); } }
        close(pin[0]); close(pin[1]); close(pout[0]); close(pout[1]);
        if (d[0]) { if (chdir(d) != 0) _exit(127); }
        execl("/bin/sh", "sh", "-c", c, (char *)NULL);
        _exit(127);
    }
    free(c); free(d);
    close(pin[0]); close(pout[1]);
    signal(SIGPIPE, SIG_IGN);
    fcntl(pout[0], F_SETFL, fcntl(pout[0], F_GETFL) | O_NONBLOCK);
    jc_procs[slot].pid = pid; jc_procs[slot].in_fd = pin[1]; jc_procs[slot].out_fd = pout[0];
    jc_procs[slot].exited = 0; jc_procs[slot].code = 0;
    return slot;
}
static int32_t jc_proc_write(int32_t h, sl_u8 data) {
    if (h < 0 || h >= JC_MAXPROCS || !jc_procs[h].pid || jc_procs[h].in_fd < 0) return -1;
    int64_t off = 0;
    while (off < data.len) { ssize_t n = write(jc_procs[h].in_fd, data.data + off, (size_t)(data.len - off)); if (n <= 0) return -1; off += n; }
    return 0;
}
/* Closes the child's stdin (EOF for it). */
static void jc_proc_close_stdin(int32_t h) {
    if (h < 0 || h >= JC_MAXPROCS || !jc_procs[h].pid) return;
    if (jc_procs[h].in_fd >= 0) { close(jc_procs[h].in_fd); jc_procs[h].in_fd = -1; }
}
/* Appends available stdout bytes, waiting up to wait_ms for some. 1 = still running, 0 = exited and drained, -1 = bad handle. */
static int32_t jc_proc_read(int32_t h, int32_t wait_ms, gs_rref out) {
    if (h < 0 || h >= JC_MAXPROCS || !jc_procs[h].pid) return -1;
    jc_proc *p = &jc_procs[h];
    fd_set rs; FD_ZERO(&rs); FD_SET(p->out_fd, &rs);
    struct timeval tv = { wait_ms / 1000, (wait_ms % 1000) * 1000 };
    int got_eof = 0;
    if (select(p->out_fd + 1, &rs, NULL, NULL, &tv) > 0) {
        char buf[16384];
        for (;;) {
            ssize_t n = read(p->out_fd, buf, sizeof buf);
            if (n > 0) { gs_bld_append(out, buf, (size_t)n); continue; }
            if (n == 0) got_eof = 1;
            break;
        }
    }
    if (!p->exited) {
        int st = 0;
        pid_t r = waitpid(p->pid, &st, WNOHANG);
        if (r == p->pid) { p->exited = 1; p->code = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + (WIFSIGNALED(st) ? WTERMSIG(st) : 0); }
        else if (r < 0 && errno == ECHILD) { p->exited = 1; p->code = 0; }   /* already reaped (SIGCHLD ignored) */
        else if (r == 0 && got_eof) {   /* stdout closed: the child is exiting; wait for it up to wait_ms */
            for (int i = 0; i < wait_ms && !p->exited; i++) {
                usleep(1000);
                r = waitpid(p->pid, &st, WNOHANG);
                if (r == p->pid) { p->exited = 1; p->code = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + (WIFSIGNALED(st) ? WTERMSIG(st) : 0); }
                else if (r < 0) { p->exited = 1; p->code = 0; }
            }
        }
    }
    if (p->exited && got_eof) return 0;
    if (p->exited) {   /* drain whatever is left */
        char buf[16384]; ssize_t n;
        while ((n = read(p->out_fd, buf, sizeof buf)) > 0) gs_bld_append(out, buf, (size_t)n);
        return 0;
    }
    return 1;
}
static int32_t jc_proc_exit_code(int32_t h) { return (h >= 0 && h < JC_MAXPROCS && jc_procs[h].pid) ? jc_procs[h].code : -1; }
static void jc_proc_kill(int32_t h) { if (h >= 0 && h < JC_MAXPROCS && jc_procs[h].pid && !jc_procs[h].exited) kill(-jc_procs[h].pid, SIGKILL); }
/* Kills if needed, reaps, frees the slot. */
static void jc_proc_close(int32_t h) {
    if (h < 0 || h >= JC_MAXPROCS || !jc_procs[h].pid) return;
    jc_proc *p = &jc_procs[h];
    if (!p->exited) { kill(-p->pid, SIGKILL); waitpid(p->pid, NULL, 0); }
    if (p->in_fd >= 0) close(p->in_fd);
    close(p->out_fd);
    memset(p, 0, sizeof *p);
}
/* Absolute path of the running executable (for spawning jgoose subagents). */
#include <mach-o/dyld.h>
static void jc_self_exe(gs_rref out) {
    char buf[4096]; uint32_t n = sizeof buf;
    if (_NSGetExecutablePath(buf, &n) == 0) { char real[4096]; if (realpath(buf, real)) gs_bld_append(out, real, strlen(real)); else gs_bld_append(out, buf, strlen(buf)); }
}

#endif
