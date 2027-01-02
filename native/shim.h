/* jgoose native shim: the parts Goose v1 stdlib lacks.
   HTTP (libcurl), subprocesses, cwd. Uses Goose generated types:
   sl_u8 (data,len) for const u8[:] and gs_rref + gs_bld_append for u8[>..]&. */
#ifndef JGOOSE_SHIM_H
#define JGOOSE_SHIM_H
#include <curl/curl.h>
#if defined(__APPLE__) && !defined(CURL_STATICLIB)
/* Lazy libcurl: on macOS the dev binary does NOT link libcurl, so starting it costs 0 dylibs
   beyond libSystem (~6 ms back on every run). On the first HTTP call jc_curl_load() dlopen()s
   the library (Homebrew curl first, then the system one) and resolves the handful of curl_*
   symbols used below into function pointers. A build that links libcurl statically (the release
   build, CURL_STATICLIB) and Linux are untouched: they link and call curl directly. */
#include <dlfcn.h>
static void *jc_curl_lib = NULL;
static int jc_curl_loaded = 0;
#define JC_CURL_SYMS(X) \
    X(CURLcode, curl_global_init, (long flags), (flags)) \
    X(CURLcode, curl_global_cleanup, (void), ()) \
    X(CURL *, curl_easy_init, (void), ()) \
    X(void, curl_easy_cleanup, (CURL *h), (h)) \
    X(CURLcode, curl_easy_setopt, (CURL *h, CURLoption o, ...), (h, o, 0)) \
    X(CURLcode, curl_easy_getinfo, (CURL *h, CURLINFO i, ...), (h, i, 0)) \
    X(CURLcode, curl_easy_perform, (CURL *h), (h)) \
    X(const char *, curl_easy_strerror, (CURLcode c), (c)) \
    X(const char *, curl_version, (void), ()) \
    X(curl_version_info_data *, curl_version_info, (CURLversion v), (v)) \
    X(struct curl_slist *, curl_slist_append, (struct curl_slist *l, const char *s), (l, s)) \
    X(void, curl_slist_free_all, (struct curl_slist *l), (l)) \
    X(void, curl_free, (void *p), (p)) \
    X(CURLU *, curl_url, (void), ()) \
    X(void, curl_url_cleanup, (CURLU *u), (u)) \
    X(CURLUcode, curl_url_set, (CURLU *u, CURLUPart w, const char *v, unsigned int f), (u, w, v, f)) \
    X(CURLUcode, curl_url_get, (const CURLU *u, CURLUPart w, char **v, unsigned int f), (u, w, v, f)) \
    X(CURLM *, curl_multi_init, (void), ()) \
    X(CURLMcode, curl_multi_cleanup, (CURLM *m), (m)) \
    X(CURLMcode, curl_multi_add_handle, (CURLM *m, CURL *h), (m, h)) \
    X(CURLMcode, curl_multi_remove_handle, (CURLM *m, CURL *h), (m, h)) \
    X(CURLMcode, curl_multi_perform, (CURLM *m, int *r), (m, r)) \
    X(CURLMcode, curl_multi_poll, (CURLM *m, struct curl_waitfd *e, unsigned int n, int t, int *r), (m, e, n, t, r)) \
    X(CURLMsg *, curl_multi_info_read, (CURLM *m, int *q), (m, q))

typedef struct jc_curl_vtable {
    CURLcode (*curl_global_init)(long);
    CURLcode (*curl_global_cleanup)(void);
    CURL *(*curl_easy_init)(void);
    void (*curl_easy_cleanup)(CURL *);
    CURLcode (*curl_easy_setopt)(CURL *, CURLoption, ...);
    CURLcode (*curl_easy_getinfo)(CURL *, CURLINFO, ...);
    CURLcode (*curl_easy_perform)(CURL *);
    const char *(*curl_easy_strerror)(CURLcode);
    const char *(*curl_version)(void);
    curl_version_info_data *(*curl_version_info)(CURLversion);
    struct curl_slist *(*curl_slist_append)(struct curl_slist *, const char *);
    void (*curl_slist_free_all)(struct curl_slist *);
    void (*curl_free)(void *);
    CURLU *(*curl_url)(void);
    void (*curl_url_cleanup)(CURLU *);
    CURLUcode (*curl_url_set)(CURLU *, CURLUPart, const char *, unsigned int);
    CURLUcode (*curl_url_get)(const CURLU *, CURLUPart, char **, unsigned int);
    CURLM *(*curl_multi_init)(void);
    CURLMcode (*curl_multi_cleanup)(CURLM *);
    CURLMcode (*curl_multi_add_handle)(CURLM *, CURL *);
    CURLMcode (*curl_multi_remove_handle)(CURLM *, CURL *);
    CURLMcode (*curl_multi_perform)(CURLM *, int *);
    CURLMcode (*curl_multi_poll)(CURLM *, struct curl_waitfd *, unsigned int, int, int *);
    CURLMsg *(*curl_multi_info_read)(CURLM *, int *);
} jc_curl_vtable;
static jc_curl_vtable jc_cv;

/* Candidate dylibs, in the same preference order jgoose.build uses for headers and -L:
   Homebrew curl (OpenSSL >= 3.5, ML-KEM) first, then the system curl as a fallback. */
static const char *jc_curl_candidates[] = {
    "/opt/homebrew/opt/curl/lib/libcurl.4.dylib",
    "/usr/local/opt/curl/lib/libcurl.4.dylib",
    "/opt/homebrew/opt/curl/lib/libcurl.dylib",
    "/usr/local/opt/curl/lib/libcurl.dylib",
    "/usr/lib/libcurl.4.dylib",
    NULL
};
/* Loads the library and every symbol it needs. 1 on success; after a failure, 0 for the rest
   of the process (the caller reports a transport error). */
static int jc_curl_load(void) {
    if (jc_curl_loaded) return jc_curl_lib != NULL;
    jc_curl_loaded = 1;
    for (int i = 0; jc_curl_candidates[i]; i++) {
        jc_curl_lib = dlopen(jc_curl_candidates[i], RTLD_LAZY | RTLD_LOCAL);
        if (jc_curl_lib) break;
    }
    if (!jc_curl_lib) return 0;
    int ok = 1;
#define JC_CURL_RESOLVE(ret, name, args, call) \
    *(void **)(&jc_cv.name) = dlsym(jc_curl_lib, #name); \
    if (!jc_cv.name) ok = 0;
    JC_CURL_SYMS(JC_CURL_RESOLVE)
#undef JC_CURL_RESOLVE
    if (!ok) { dlclose(jc_curl_lib); jc_curl_lib = NULL; return 0; }
    return 1;
}
#define curl_global_init jc_cv.curl_global_init
#define curl_global_cleanup jc_cv.curl_global_cleanup
#define curl_easy_init jc_cv.curl_easy_init
#define curl_easy_cleanup jc_cv.curl_easy_cleanup
#define curl_easy_setopt jc_cv.curl_easy_setopt
#define curl_easy_getinfo jc_cv.curl_easy_getinfo
#define curl_easy_perform jc_cv.curl_easy_perform
#define curl_easy_strerror jc_cv.curl_easy_strerror
#define curl_version jc_cv.curl_version
#define curl_version_info jc_cv.curl_version_info
#define curl_slist_append jc_cv.curl_slist_append
#define curl_slist_free_all jc_cv.curl_slist_free_all
#define curl_free jc_cv.curl_free
#define curl_url jc_cv.curl_url
#define curl_url_cleanup jc_cv.curl_url_cleanup
#define curl_url_set jc_cv.curl_url_set
#define curl_url_get jc_cv.curl_url_get
#define curl_multi_init jc_cv.curl_multi_init
#define curl_multi_cleanup jc_cv.curl_multi_cleanup
#define curl_multi_add_handle jc_cv.curl_multi_add_handle
#define curl_multi_remove_handle jc_cv.curl_multi_remove_handle
#define curl_multi_perform jc_cv.curl_multi_perform
#define curl_multi_poll jc_cv.curl_multi_poll
#define curl_multi_info_read jc_cv.curl_multi_info_read
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <sys/wait.h>
#include <sys/select.h>
#include <poll.h>
#include <time.h>
#include <fcntl.h>
#include <termios.h>
#include <errno.h>
#include <limits.h>
#include <strings.h>
#include <sys/utsname.h>
#include <sys/stat.h>

/* pipe() whose fds are close-on-exec, so later children never inherit them
   (otherwise a sibling holding a write end keeps the reader from seeing EOF). */
static int jc_pipe(int fds[2]) {
    if (pipe(fds) != 0) return -1;
    fcntl(fds[0], F_SETFD, FD_CLOEXEC); fcntl(fds[1], F_SETFD, FD_CLOEXEC);
    return 0;
}
/* Wait up to timeout_ms (<0 forever) for fd to be readable. poll(), so fds >= FD_SETSIZE are fine. */
static int jc_wait_fd(int fd, int timeout_ms) {
    struct pollfd p = { fd, POLLIN, 0 };
    int r = poll(&p, 1, timeout_ms);
    return r > 0 ? 1 : r;
}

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

/* ---- Post-quantum TLS policy -------------------------------------------------------------
   JGOOSE_PQ_TLS = require (default) | prefer | off.
   require: every TLS connection must agree its keys with a hybrid ML-KEM group (FIPS 203),
            so traffic recorded today cannot be decrypted later by a quantum computer. The group
            list holds only ML-KEM groups, so a server without them fails the handshake: there is
            no silent fallback. Plain http:// is refused except to loopback, and redirects may only
            go to https. A TLS library without ML-KEM (LibreSSL, SecureTransport, OpenSSL < 3.5)
            is refused before connecting.
   prefer:  offer ML-KEM first, accept classical (X25519/P-256) key exchange.
   off:     the TLS library's defaults.
   Server authentication still uses the classical WebPKI certificate chain (RSA/ECDSA): no
   public CA issues ML-DSA certificates yet. A future quantum attacker cannot use that to read
   recorded traffic, only to impersonate a server live. */
#define JC_PQ_GROUPS "X25519MLKEM768:SecP256r1MLKEM768:SecP384r1MLKEM1024"
#define JC_PQ_PREFER "X25519MLKEM768:SecP256r1MLKEM768:X25519:secp256r1:secp384r1"
enum { JC_PQ_OFF = 0, JC_PQ_PREFER_MODE = 1, JC_PQ_REQUIRE = 2 };

static int jc_pq_mode(void) {
    const char *e = getenv("JGOOSE_PQ_TLS");
    if (!e || !e[0] || strcmp(e, "require") == 0 || strcmp(e, "on") == 0 || strcmp(e, "1") == 0) return JC_PQ_REQUIRE;
    if (strcmp(e, "prefer") == 0) return JC_PQ_PREFER_MODE;
    if (strcmp(e, "off") == 0 || strcmp(e, "0") == 0) return JC_PQ_OFF;
    return JC_PQ_REQUIRE;   /* unknown value: fail safe */
}
static const char *jc_pq_mode_name(int m) { return m == JC_PQ_REQUIRE ? "require" : m == JC_PQ_PREFER_MODE ? "prefer" : "off"; }

static const char *jc_ssl_backend(void) {
    curl_version_info_data *d = curl_version_info(CURLVERSION_NOW);
    return (d && d->ssl_version) ? d->ssl_version : "";
}
/* True when libcurl's TLS backend implements the hybrid ML-KEM groups: OpenSSL >= 3.5,
   BoringSSL or AWS-LC. Anything else is treated as lacking them. */
static int jc_pq_backend_ok(void) {
    const char *v = jc_ssl_backend();
    if (strncmp(v, "BoringSSL", 9) == 0 || strncmp(v, "AWS-LC", 6) == 0) return 1;
    if (strncmp(v, "OpenSSL/", 8) != 0) return 0;
    int major = 0, minor = 0;
    if (sscanf(v + 8, "%d.%d", &major, &minor) != 2) return 0;
    if (strstr(v, "quic")) return 0;   /* quictls forks predate ML-KEM */
    return major > 3 || (major == 3 && minor >= 5);
}

static int jc_url_is(const char *u, const char *scheme) {
    size_t n = strlen(scheme);
    return strncasecmp(u, scheme, n) == 0;
}
/* Loopback host (localhost, 127.x.x.x, [::1]) in an http(s) URL. libcurl's own parser picks the host, so this check
   and the connection can never disagree (http://evil?@localhost/ goes to evil). Unparsable URLs are not loopback. */
static int jc_url_loopback(const char *u) {
    CURLU *p = curl_url();
    char *h = NULL;
    int ok = 0;
    if (p && curl_url_set(p, CURLUPART_URL, u, 0) == CURLUE_OK && curl_url_get(p, CURLUPART_HOST, &h, 0) == CURLUE_OK && h)
        ok = strcasecmp(h, "localhost") == 0 || strcmp(h, "[::1]") == 0
            || (strncmp(h, "127.", 4) == 0 && h[strspn(h, "0123456789.")] == 0);   /* a literal, not 127.example.com */
    curl_free(h); curl_url_cleanup(p);
    return ok;
}

/* TLS roots. SSL_CERT_FILE wins. On macOS, a libcurl built with Apple SecTrust (Homebrew curl,
   the release build) verifies against the system keychain; /etc/ssl/cert.pem there lacks newer
   roots. Elsewhere a statically linked build has one compiled-in CA path and distros differ,
   so use the first bundle that exists. */
static int jc_curl_feature(const char *name) {
    curl_version_info_data *d = curl_version_info(CURLVERSION_NOW);
    if (!d || d->age < CURLVERSION_ELEVENTH || !d->feature_names) return 0;
    for (const char *const *f = d->feature_names; *f; f++) if (strcmp(*f, name) == 0) return 1;
    return 0;
}
static void jc_tls_roots(CURL *c) {
    const char *env = getenv("SSL_CERT_FILE");
    if (env && env[0] && access(env, R_OK) == 0) { curl_easy_setopt(c, CURLOPT_CAINFO, env); return; }
#ifdef __APPLE__
    if (jc_curl_feature("AppleSecTrust")) curl_easy_setopt(c, CURLOPT_SSL_OPTIONS, (long)CURLSSLOPT_NATIVE_CA);
#else
    static const char *cand[] = { "/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt",
        "/etc/ssl/ca-bundle.pem", "/etc/ssl/cert.pem", "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem", NULL };
    for (int i = 0; cand[i]; i++) if (access(cand[i], R_OK) == 0) { curl_easy_setopt(c, CURLOPT_CAINFO, cand[i]); return; }
#endif
}

/* Applies roots + the PQ policy to a handle for url. Returns NULL, or why the request is refused
   (copied into err, size n). */
static const char *jc_tls_setup(CURL *c, const char *url, char *err, size_t n) {
    jc_tls_roots(c);
    int mode = jc_pq_mode();
    if (mode == JC_PQ_OFF) return NULL;
    int tls = jc_url_is(url, "https://"), loop = jc_url_loopback(url);
    if (mode == JC_PQ_REQUIRE) {
        if (!tls && !loop) {
            snprintf(err, n, "refusing unencrypted request to %s: post-quantum TLS is required (use https, or set JGOOSE_PQ_TLS=off)", url);
            return err;
        }
        if (!loop) curl_easy_setopt(c, CURLOPT_REDIR_PROTOCOLS_STR, "https");
        if (tls) {
            if (!jc_pq_backend_ok()) {
                snprintf(err, n, "post-quantum TLS is required but this build's TLS library (%s) has no ML-KEM key exchange; "
                         "build against libcurl with OpenSSL >= 3.5, or set JGOOSE_PQ_TLS=prefer to allow classical TLS", jc_ssl_backend());
                return err;
            }
            curl_easy_setopt(c, CURLOPT_SSLVERSION, (long)CURL_SSLVERSION_TLSv1_3);
            curl_easy_setopt(c, CURLOPT_SSL_EC_CURVES, JC_PQ_GROUPS);
        }
    } else if (tls && jc_pq_backend_ok()) {
        curl_easy_setopt(c, CURLOPT_SSL_EC_CURVES, JC_PQ_PREFER);
    }
    return NULL;
}

/* Text added to a TLS handshake failure under require mode. */
static void jc_tls_hint(CURLcode rc, const char *url, gs_rref out) {
    if (jc_pq_mode() != JC_PQ_REQUIRE || !jc_url_is(url, "https://")) return;
    if (rc != CURLE_SSL_CONNECT_ERROR && rc != CURLE_SSL_CIPHER) return;
    static const char h[] = " (post-quantum TLS is required and the server may not support ML-KEM key exchange; "
                            "set JGOOSE_PQ_TLS=prefer to allow classical TLS)";
    gs_bld_append(out, h, sizeof h - 1);
}

/* The same policy for the curl CLI (MCP over HTTP needs response headers): appends `curl -K`
   config lines for url to out and returns 0, or appends why the request is refused and returns -1.
   Under require the group list holds only ML-KEM groups, so a curl CLI whose TLS library lacks
   them fails (exit 4 or 35) instead of falling back. */
static int32_t jc_tls_curl_config(sl_u8 url, gs_rref out) {
#if defined(__APPLE__) && !defined(CURL_STATICLIB)
    if (!jc_curl_load()) return -1;
#endif
    int mode = jc_pq_mode();
    if (mode != JC_PQ_REQUIRE) return 0;   /* prefer: the CLI's own defaults (unknown group names would fail LibreSSL) */
    char *u = jc_cstr(url);
    int tls = jc_url_is(u, "https://"), loop = jc_url_loopback(u);
    char b[640];
    if (!tls && !loop) {
        snprintf(b, sizeof b, "refusing unencrypted request to %s: post-quantum TLS is required (use https, or set JGOOSE_PQ_TLS=off)", u);
        gs_bld_append(out, b, strlen(b)); free(u); return -1;
    }
    free(u);
    if (!loop) { static const char p[] = "proto = \"=https\"\nproto-redir = \"=https\"\n"; gs_bld_append(out, p, sizeof p - 1); }
    if (tls) { static const char t[] = "tlsv1.3\ncurves = \"" JC_PQ_GROUPS "\"\n"; gs_bld_append(out, t, sizeof t - 1); }
    return 0;
}

/* Human-readable TLS status for `jgoose --tls-info`. */
static void jc_tls_info(gs_rref out) {
#if defined(__APPLE__) && !defined(CURL_STATICLIB)
    if (!jc_curl_load()) { gs_bld_append(out, "libcurl could not be loaded\n", 27); return; }
#endif
    curl_version_info_data *d = curl_version_info(CURLVERSION_NOW);
    char b[768];
    int mode = jc_pq_mode(), ok = jc_pq_backend_ok();
    const char *state = mode == JC_PQ_OFF ? "off (library defaults)"
        : !ok ? (mode == JC_PQ_REQUIRE ? "REQUIRED BUT UNAVAILABLE: https requests will be refused" : "unavailable, classical TLS only")
        : mode == JC_PQ_REQUIRE ? "required (" JC_PQ_GROUPS ")" : "preferred (" JC_PQ_PREFER ")";
    snprintf(b, sizeof b, "libcurl %s, TLS library %s\npost-quantum key exchange (JGOOSE_PQ_TLS=%s): %s\n",
             d ? d->version : "?", jc_ssl_backend(), jc_pq_mode_name(mode), state);
    gs_bld_append(out, b, strlen(b));
}

/* "scheme://host[:port]" of an http(s) URL as libcurl will connect to it (lower case, punycode, default port left out),
   so an approval names the real site. Returns 0 if the URL has none. */
static int32_t jc_url_origin(sl_u8 url, gs_rref out) {
#if defined(__APPLE__) && !defined(CURL_STATICLIB)
    if (!jc_curl_load()) return 0;
#endif
    char *u = jc_cstr(url), *s = NULL, *h = NULL, *p = NULL;
    CURLU *c = curl_url();
    int ok = 0;
    if (c && strlen(u) == (size_t)url.len && curl_url_set(c, CURLUPART_URL, u, 0) == CURLUE_OK
        && curl_url_get(c, CURLUPART_SCHEME, &s, 0) == CURLUE_OK && (strcmp(s, "http") == 0 || strcmp(s, "https") == 0)) {
        CURLUcode rc = CURLUE_LACKS_IDN;
#ifdef CURLU_PUNYCODE
        rc = curl_url_get(c, CURLUPART_HOST, &h, CURLU_PUNYCODE);
#endif
        if (rc != CURLUE_OK) rc = curl_url_get(c, CURLUPART_HOST, &h, 0);
        if (rc == CURLUE_OK && h && h[0]) {
            ok = 1;
            for (char *q = h; *q; q++) if (*q >= 'A' && *q <= 'Z') *q += 32;
            gs_bld_append(out, s, strlen(s)); gs_bld_append(out, "://", 3); gs_bld_append(out, h, strlen(h));
            if (curl_url_get(c, CURLUPART_PORT, &p, CURLU_NO_DEFAULT_PORT) == CURLUE_OK && p) {
                gs_bld_append(out, ":", 1); gs_bld_append(out, p, strlen(p));
            }
        }
    }
    curl_free(s); curl_free(h); curl_free(p); curl_url_cleanup(c); free(u);
    return ok;
}

/* Blocking request. method "GET"/"POST". Appends body to out.
   Returns HTTP status, or -curlcode on transport error (message in out).
   With redir, redirects are not followed: the absolute target is appended to it instead. */
static int32_t jc_http_to(sl_u8 method, sl_u8 url, sl_u8 headers, sl_u8 body, int32_t timeout_s, gs_rref out, gs_rref *redir) {
#if defined(__APPLE__) && !defined(CURL_STATICLIB)
    if (!jc_curl_load()) { gs_bld_append(out, "libcurl could not be loaded", 26); return -1; }
#endif
    static int inited = 0;
    if (!inited) { curl_global_init(CURL_GLOBAL_DEFAULT); inited = 1; }
    CURL *c = curl_easy_init();
    if (!c) return -1;
    char *u = jc_cstr(url), *m = jc_cstr(method);
    struct curl_slist *hl = jc_headers(headers);
    curl_easy_setopt(c, CURLOPT_URL, u);
    curl_easy_setopt(c, CURLOPT_CUSTOMREQUEST, m);
    curl_easy_setopt(c, CURLOPT_HTTPHEADER, hl);
    curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, redir ? 0L : 1L);
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, 30L);
    char perr[512];
    if (jc_tls_setup(c, u, perr, sizeof perr)) {
        gs_bld_append(out, perr, strlen(perr));
        curl_slist_free_all(hl); curl_easy_cleanup(c); free(u); free(m);
        return -1000;
    }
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
        jc_tls_hint(rc, u, out);
        status = -(long)rc;
    } else {
        curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &status);
        char *to = NULL;
        if (redir && curl_easy_getinfo(c, CURLINFO_REDIRECT_URL, &to) == CURLE_OK && to) gs_bld_append(*redir, to, strlen(to));
    }
    curl_slist_free_all(hl);
    curl_easy_cleanup(c);
    free(u); free(m);
    return (int32_t)status;
}
static int32_t jc_http(sl_u8 method, sl_u8 url, sl_u8 headers, sl_u8 body, int32_t timeout_s, gs_rref out) {
    return jc_http_to(method, url, headers, body, timeout_s, out, NULL);
}
static int32_t jc_http_get1(sl_u8 url, sl_u8 headers, int32_t timeout_s, gs_rref out, gs_rref redirect) {
    sl_u8 get = { (void *)"GET", 3 }, none = { (void *)"", 0 };
    return jc_http_to(get, url, headers, none, timeout_s, out, &redirect);
}

/* Streaming request (for SSE): start, then poll repeatedly.
   jc_stream_poll appends whatever bytes arrived (waiting up to wait_ms) and
   returns 1 while running, 0 when finished OK, <0 on transport error.
   jc_stream_status gives the HTTP status; jc_stream_close frees. One slot table. */
#define JC_MAXSTREAMS 16
typedef struct { CURLM *m; CURL *c; struct curl_slist *hl; char *buf; size_t len, cap; int done; int err; char *body; char *url; char *perr; } jc_stream;
static jc_stream jc_streams[JC_MAXSTREAMS];

static size_t jc_write_mem(char *ptr, size_t sz, size_t n, void *ud) {
    jc_stream *s = (jc_stream *)ud;
    size_t k = sz * n;
    if (s->len + k > s->cap) { s->cap = (s->len + k) * 2 + 4096; s->buf = (char *)realloc(s->buf, s->cap); }
    memcpy(s->buf + s->len, ptr, k); s->len += k;
    return k;
}

static int32_t jc_stream_open(sl_u8 url, sl_u8 headers, sl_u8 body) {
#if defined(__APPLE__) && !defined(CURL_STATICLIB)
    if (!jc_curl_load()) return -1;
#endif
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
    /* A dead connection must not hang a turn forever: 30s to connect, and abort if
       under 1 byte/s arrives for 180s (providers send SSE keepalives while thinking). */
    curl_easy_setopt(s->c, CURLOPT_CONNECTTIMEOUT, 30L);
    char perr[512];
    if (jc_tls_setup(s->c, u, perr, sizeof perr)) {   /* refused: report it on the first poll */
        s->perr = strdup(perr); s->done = 1; s->err = -1000; s->url = u;
        return slot;
    }
    curl_easy_setopt(s->c, CURLOPT_LOW_SPEED_LIMIT, 1L);
    curl_easy_setopt(s->c, CURLOPT_LOW_SPEED_TIME, 180L);
    curl_easy_setopt(s->c, CURLOPT_WRITEFUNCTION, jc_write_mem);
    curl_easy_setopt(s->c, CURLOPT_WRITEDATA, s);
    curl_multi_add_handle(s->m, s->c);
    s->url = u;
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
    if (s->err && s->done) {
        if (s->perr) { gs_bld_append(out, s->perr, strlen(s->perr)); return s->err; }
        const char *e = curl_easy_strerror((CURLcode)(-s->err)); gs_bld_append(out, e, strlen(e));
        jc_tls_hint((CURLcode)(-s->err), s->url, out);
        return s->err;
    }
    return s->done ? 0 : 1;
}

/* Seconds the server asked to wait before a retry (Retry-After), 0 if it did not say. */
static int32_t jc_stream_retry_after(int32_t h) {
    if (h < 0 || h >= JC_MAXSTREAMS || !jc_streams[h].c) return 0;
#if LIBCURL_VERSION_NUM >= 0x074200   /* CURLINFO_RETRY_AFTER is an enum value (7.66.0), not a macro */
    curl_off_t w = 0;
    if (curl_easy_getinfo(jc_streams[h].c, CURLINFO_RETRY_AFTER, &w) == CURLE_OK && w > 0) return w > 3600 ? 3600 : (int32_t)w;
#endif
    return 0;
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
    free(s->buf); free(s->body); free(s->url); free(s->perr);
    memset(s, 0, sizeof *s);
}

static int jc_raw_on = 0;
static unsigned char jc_inbuf[65536];   /* stdin bytes read ahead by jc_read_byte */
static int jc_inlen = 0, jc_inpos = 0;
static int32_t jc_read_byte(int32_t timeout_ms);
static volatile pid_t jc_run_pgid = 0;   /* process group of the running jc_run command, 0 if none */
static void jc_kill_children(void);
static void jc_install_cleanup(void);
static volatile sig_atomic_t jc_run_sigint = 0;
static void jc_run_on_sigint(int sig) { (void)sig; jc_run_sigint = 1; }
static int jc_run_cancel = 0;            /* 1 if the user cancelled the last jc_run command */
static int32_t jc_run_cancelled(void) { return jc_run_cancel; }

/* An Esc byte also starts every arrow, wheel, mouse, Alt+key and paste sequence. It counts as the Esc key
   only when nothing follows it for this long (same wait as tv::read_key). */
#define JC_ESC_WAIT_MS 100
static int64_t jc_now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000; }
static int jc_in_paste = 0;   /* the TUI has read the start of a paste but not its end */
static void jc_paste_open(int32_t on) { jc_in_paste = on; }
/* Looks for Ctrl+C or a lone Esc in n pending input bytes. Returns the offset just after it, 0 if there is none,
   or -1 if the input ends in an Esc that may still turn out to be the start of a sequence. */
static int jc_find_cancel(const unsigned char *b, int n) {
    int i = 0;
    while (i < n) {
        if (b[i] == 3) return i + 1;
        if (b[i] != 27) { i++; continue; }
        if (i + 1 >= n) return -1;
        if (b[i + 1] == 27) {                     /* Esc Esc, unless it is Alt+arrow (Esc Esc [ A) */
            if (i + 2 >= n) return -1;
            if (b[i + 2] != '[' && b[i + 2] != 'O') return i + 1;
            i++; continue;
        }
        if (b[i + 1] != '[') { i += b[i + 1] == 'O' ? 3 : 2; continue; }
        if (n - i >= 6 && !memcmp(b + i, "\x1b[200~", 6)) {   /* bracketed paste: nothing inside it is a key */
            int j = i + 6;
            while (j + 6 <= n && memcmp(b + j, "\x1b[201~", 6)) j++;
            if (j + 6 > n) return 0;
            i = j + 6; continue;
        }
        i += 2;
        while (i < n && b[i] >= 0x20 && b[i] < 0x40) i++;     /* CSI parameters, then the final byte */
        if (i < n && b[i] != 27 && b[i] != 3) i++;
    }
    return 0;
}
/* True when the user pressed Esc or Ctrl+C in the raw-mode terminal. Every other key stays buffered for the TUI. */
static int jc_input_cancel(void) {
    static int64_t esc_at = 0;   /* when the trailing Esc was first seen, 0 = none */
    if (jc_wait_fd(0, 0) > 0) {
        if (jc_inpos > 0) { memmove(jc_inbuf, jc_inbuf + jc_inpos, (size_t)(jc_inlen - jc_inpos)); jc_inlen -= jc_inpos; jc_inpos = 0; }
        if (jc_inlen == (int)sizeof jc_inbuf) jc_inlen = 0;   /* 64 KB of unread keys: drop them, keep Esc working */
        ssize_t n = read(0, jc_inbuf + jc_inlen, sizeof jc_inbuf - (size_t)jc_inlen);
        if (n > 0) { jc_inlen += (int)n; esc_at = 0; }
    }
    /* The rest of an open paste is not keys and stays buffered: the TUI reads it even when a cancel follows it. */
    int from = jc_inpos;
    if (jc_in_paste) {
        while (from + 6 <= jc_inlen && memcmp(jc_inbuf + from, "\x1b[201~", 6)) from++;
        if (from + 6 > jc_inlen) { esc_at = 0; return 0; }
        from += 6;
    }
    int k = jc_find_cancel(jc_inbuf + from, jc_inlen - from);
    if (k < 0) {
        int64_t now = jc_now_ms();
        if (!esc_at) esc_at = now;
        if (now - esc_at < JC_ESC_WAIT_MS) return 0;
        k = jc_inlen - from;
    }
    esc_at = 0;
    if (k <= 0) return 0;
    if (from == jc_inpos) { jc_inpos += k; return 1; }
    memmove(jc_inbuf + from, jc_inbuf + from + k, (size_t)(jc_inlen - from - k));
    jc_inlen -= k;
    return 1;
}

/* Sandbox (O5): while jc_sb_argv is set, jc_run execs  <prefix...> /bin/sh -c cmd  instead of /bin/sh -c cmd.
   spec = NUL-separated prefix args. An empty spec with a message blocks commands; both empty disables.
   With a prefix, hint is appended to output that looks like a sandbox denial. jc_proc_open is never wrapped. */
static char **jc_sb_argv = NULL;
static int jc_sb_argc = 0;
static char *jc_sb_hint = NULL;
static void jc_sandbox_set(sl_u8 spec, sl_u8 hint) {
    if (jc_sb_argv) { for (int i = 0; i < jc_sb_argc; i++) free(jc_sb_argv[i]); free(jc_sb_argv); }
    jc_sb_argv = NULL; jc_sb_argc = 0;
    free(jc_sb_hint); jc_sb_hint = jc_cstr(hint);
    if (spec.len == 0) return;
    int n = 1; for (int64_t i = 0; i < spec.len; i++) if (spec.data[i] == 0) n++;
    jc_sb_argv = calloc((size_t)n + 4, sizeof(char *));
    int64_t st = 0;
    for (int64_t i = 0; i <= spec.len; i++) {
        if (i == spec.len || spec.data[i] == 0) {
            if (i > st) { char *a = malloc((size_t)(i - st) + 1); memcpy(a, spec.data + st, (size_t)(i - st)); a[i - st] = 0; jc_sb_argv[jc_sb_argc++] = a; }
            st = i + 1;
        }
    }
}
/* Backend paths come from the system allowlist in sandbox.goose. Require a regular
   executable and a root-owned, non-writable chain, with no symlink components.
   Check effective identity before using access(), which checks the real identity. */
static int jc_sb_trusted(const char *path) {
    char resolved[PATH_MAX];
    if (path[0] != '/' || geteuid() != getuid() || getegid() != getgid() ||
        !realpath(path, resolved) || strcmp(path, resolved) != 0 || access(path, X_OK) != 0) return 0;
    for (int file = 1; ; file = 0) {
        struct stat st;
        if (lstat(resolved, &st) != 0 || st.st_uid != 0 || (st.st_mode & (S_IWGRP | S_IWOTH)) ||
            !(file ? S_ISREG(st.st_mode) : S_ISDIR(st.st_mode)) || access(resolved, W_OK) == 0) return 0;
        if (!strcmp(resolved, "/")) return 1;
        char *slash = strrchr(resolved, '/');
        if (slash == resolved) slash[1] = 0;
        else *slash = 0;
    }
}
static int32_t jc_is_macos(void) {
#ifdef __APPLE__
    return 1;
#else
    return 0;
#endif
}
static int32_t jc_setenv(sl_u8 name, sl_u8 val) {
    char *n = jc_cstr(name), *v = jc_cstr(val);
    int r = val.len ? setenv(n, v, 1) : unsetenv(n);
    free(n); free(v); return r;
}
static int jc_sb_denied(const char *o, size_t n) {
    static const char *pats[] = { "Operation not permitted", "Read-only file system", "Could not resolve host",
        "Network is unreachable", "Temporary failure in name resolution", "Failed to connect", "Couldn't connect",
        "Permission denied", "sandbox", NULL };
    for (int k = 0; pats[k]; k++) { size_t m = strlen(pats[k]); for (size_t i = 0; i + m <= n; i++) if (!memcmp(o + i, pats[k], m)) return 1; }
    return 0;
}

#ifdef __linux__
#include <sys/prctl.h>
#endif
#include <sys/socket.h>
/* Provider API keys are for jgoose's own requests. A child gets an environment without them, whatever it is: even a
   git command can run a program the model has set up. jc_env_keys says when the next child is one of two others:
   1, a command the user typed: the keys are in its environment. JGOOSE_KEEP_KEYS=1 does the same for every child
      but a jgoose.
   2, another jgoose: no key in its environment either, where other programs of the user could read them until that
      jgoose has hidden them. It inherits a descriptor that holds them as "NAME=value" lines, its number in
      JGOOSE_KEY_FD, and takes them from there before its main() runs (jc_keys_start).
   The list is built before fork(), because the child may only make async-signal-safe calls. */
extern char **environ;
static int jc_pass_keys;
static int jc_key_fd = -1;       /* that descriptor, open here from jc_child_env to jc_child_env_free */
static char jc_key_fd_var[40];   /* "JGOOSE_KEY_FD=<its number>", the last entry of such a child's environment */
static void jc_env_keys(int32_t on) { jc_pass_keys = on; }
static int jc_env_secret(const char *e) {
    static const char *names[] = { "ANTHROPIC_API_KEY=", "OPENAI_API_KEY=", "OPENROUTER_API_KEY=", "ANTHROPIC_AUTH_TOKEN=", NULL };
    for (int i = 0; names[i]; i++) if (strncmp(e, names[i], strlen(names[i])) == 0) return 1;
    return 0;
}
/* Keeps the keys out of what other programs of this user can read about this process, so that a command outside the
   sandbox cannot look them up in its parent. The system shows the environment block a process was started with
   (/proc/PID/environ, `ps eww`): the keys move to the heap, where getenv() and children still find them, and the
   block is overwritten. Linux can also close /proc/PID to others, memory included; that ends with exec, so children
   are not affected.
   A constructor: it runs before main() and before the Goose runtime, as early as code of the program can. Keys in
   the environment can be read from the start of the program until here; a jgoose started by jgoose has none there.
   Its keys are on the descriptor JGOOSE_KEY_FD names: read to the end once /proc/PID is closed, and closed, so that
   no command started later inherits it. Only provider keys are taken from it. */
__attribute__((constructor)) static void jc_keys_start(void) {
#ifdef __linux__
    prctl(PR_SET_DUMPABLE, 0, 0, 0, 0);
#endif
    for (char **e = environ; e && *e; e++) {
        if (!jc_env_secret(*e)) continue;
        char *c = strdup(*e);
        if (!c) continue;
        volatile char *p = *e;
        *e = c;
        while (*p) *p++ = 0;
    }
    const char *v = getenv("JGOOSE_KEY_FD");
    if (!v) return;
    char *end; long fd = strtol(v, &end, 10);
    int bad = end == v || *end || fd < 3 || fd > INT_MAX;
    unsetenv("JGOOSE_KEY_FD");
    char buf[32768]; size_t n = 0; ssize_t r = 0;
    while (!bad && n < sizeof buf && (r = read((int)fd, buf + n, sizeof buf - n)) != 0) {
        if (r > 0) n += (size_t)r; else if (errno != EINTR) bad = 1;
    }
    if (n == sizeof buf) bad = 1;   /* more than any keys: the last line would be cut */
    if (bad) {
        dprintf(2, "jgoose: JGOOSE_KEY_FD must be the number of an open descriptor, 3 or above, with NAME=value lines; no key was taken from it\n");
        return;
    }
    close((int)fd);
    for (char *l = buf, *nl; l < buf + n; l = nl + 1) {
        nl = (char *)memchr(l, '\n', (size_t)(buf + n - l));
        if (!nl) break;   /* every line ends with a line break */
        *nl = 0;
        char *eq = strchr(l, '=');
        if (jc_env_secret(l)) { *eq = 0; setenv(l, eq + 1, 1); }
    }
    for (volatile char *p = buf; p < buf + n; p++) *p = 0;
}
/* The keys as lines in a socket for a child that is another jgoose: jc_key_fd is the end the child inherits, the
   other end is closed again, so the child reads to the end without anybody writing. A socket and not a pipe or a
   file: those another program of the user can open through /proc/PID/fd while the child has not yet closed /proc/PID.
   len: the length of the lines. 0, or -1 when there is no such socket now. */
static int jc_key_socket(size_t len) {
    int sv[2];
    char *buf = (char *)malloc(len);
    if (!buf) return -1;
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0) { free(buf); return -1; }
    size_t n = 0;
    for (char **e = environ; *e; e++) {
        if (!jc_env_secret(*e) || strchr(*e, '\n')) continue;   /* a value with a line break is no key: not sent, as with ssh */
        size_t l = strlen(*e);
        memcpy(buf + n, *e, l); buf[n + l] = '\n'; n += l + 1;
    }
    /* 10 or above: a shell script has the numbers below for files of its own (bench ties a run to descriptor 3) */
    int fd = fcntl(sv[0], F_DUPFD, 10);
    fcntl(sv[1], F_SETFL, O_NONBLOCK);   /* nobody reads yet: lines that do not fit in the socket are an error, not a wait */
    ssize_t w = write(sv[1], buf, n);
    close(sv[0]); close(sv[1]); free(buf);
    if (fd < 0 || w != (ssize_t)n) { if (fd >= 0) close(fd); return -1; }
    jc_key_fd = fd;
    snprintf(jc_key_fd_var, sizeof jc_key_fd_var, "JGOOSE_KEY_FD=%d", fd);
    return 0;
}
/* The environment for a child: environ itself, or a malloc'd copy of its pointers without the keys (jc_child_env_free),
   for another jgoose with the descriptor of jc_key_socket named at its end.
   *fail is set when that cannot be made: the caller then starts no child, not one that gets the keys after all. */
static char **jc_child_env(int *fail) {
    *fail = 0;
    const char *keep = getenv("JGOOSE_KEEP_KEYS");
    if (!environ || jc_pass_keys == 1 || (!jc_pass_keys && keep && !strcmp(keep, "1"))) return environ;
    size_t n = 0, len = 0;
    for (; environ[n]; n++) if (jc_env_secret(environ[n])) len += strlen(environ[n]) + 1;
    char **e = (char **)malloc((n + 2) * sizeof *e);
    if (!e) { *fail = 1; return NULL; }
    size_t k = 0;
    for (size_t i = 0; i < n; i++) if (!jc_env_secret(environ[i])) e[k++] = environ[i];
    if (jc_pass_keys == 2 && len > 0) {
        if (jc_key_socket(len) != 0) { free(e); *fail = 1; return NULL; }
        e[k++] = jc_key_fd_var;
    }
    e[k] = NULL;
    return e;
}
static void jc_child_env_free(char **e) {
    if (e != environ) free(e);
    if (jc_key_fd >= 0) { close(jc_key_fd); jc_key_fd = -1; }
}

/* Kills the command's process group, or the process itself if it has not made its own group yet. */
static void jc_run_kill(pid_t pid) { if (kill(-pid, SIGKILL) != 0) kill(pid, SIGKILL); }
/* The running command, one at a time. Goose code steps it itself when the window has to be redrawn meanwhile:
   C may not call back into Goose. */
static struct {
    pid_t pid; int fd, timed_out, cancelled, reaped, status;
    int64_t timeout_ms, out0, idle_after_exit;
    struct timespec t0, t_exit;
    void (*old_int)(int);
} jc_r;

/* Starts `/bin/sh -c cmd` in cwd (empty = current), stdout+stderr merged into out. timeout_ms <= 0 means none.
   Returns 0, or -1 on spawn failure. After 0, call jc_run_step until it returns 0, then jc_run_end. */
static int32_t jc_run_start(sl_u8 cmd, sl_u8 cwd, int64_t timeout_ms, gs_rref out) {
    int fds[2];
    jc_run_cancel = 0;
    if (jc_pipe(fds) != 0) return -1;
    char *c = jc_cstr(cmd), *d = jc_cstr(cwd);
    int nokeys; char **envp = jc_child_env(&nokeys);
    pid_t pid = nokeys ? -1 : fork();
    if (pid < 0) { free(c); free(d); if (!nokeys) jc_child_env_free(envp); close(fds[0]); close(fds[1]); return -1; }
    jc_install_cleanup();
    if (pid > 0) jc_run_pgid = pid;
    if (pid == 0) {
        /* Own session, so no controlling terminal: otherwise a sandboxed command could open /dev/tty and push
           keystrokes (TIOCSTI) into jgoose or the user's shell. Also makes pid a process group for kill(-pid). */
        if (setsid() < 0) _exit(127);
        signal(SIGPIPE, SIG_DFL);   /* jgoose ignores it for its own pipes; an ignored signal would be inherited */
        dup2(fds[1], 1); dup2(fds[1], 2);
        close(fds[0]); close(fds[1]);
        int devnull = open("/dev/null", O_RDONLY); if (devnull >= 0) { dup2(devnull, 0); close(devnull); }
        if (d[0]) { if (chdir(d) != 0) _exit(127); }
        if (jc_sb_argv) {
            jc_sb_argv[jc_sb_argc] = "/bin/sh"; jc_sb_argv[jc_sb_argc + 1] = "-c";
            jc_sb_argv[jc_sb_argc + 2] = c; jc_sb_argv[jc_sb_argc + 3] = NULL;
            if (jc_sb_trusted(jc_sb_argv[0])) execve(jc_sb_argv[0], jc_sb_argv, envp);
            dprintf(2, "sandbox: cannot start %s\n", jc_sb_argv[0]);
        } else if (jc_sb_hint && jc_sb_hint[0]) dprintf(2, "%s\n", jc_sb_hint);
        else execle("/bin/sh", "sh", "-c", c, (char *)NULL, envp);
        _exit(127);
    }
    close(fds[1]);
    free(c); free(d); jc_child_env_free(envp);
    memset(&jc_r, 0, sizeof jc_r);
    jc_r.pid = pid; jc_r.fd = fds[0]; jc_r.timeout_ms = timeout_ms; jc_r.out0 = out.hdr->len;
    clock_gettime(CLOCK_MONOTONIC, &jc_r.t0); jc_r.t_exit = jc_r.t0;
    /* Ctrl+C (plain mode, SIGINT) or Esc / Ctrl+C (TUI raw mode, read from stdin) cancels the command, not jgoose. */
    jc_run_sigint = 0;
    jc_r.old_int = signal(SIGINT, jc_run_on_sigint);
    return 0;
}

static int64_t jc_ms_since(struct timespec t) {
    struct timespec now; clock_gettime(CLOCK_MONOTONIC, &now);
    return (int64_t)(now.tv_sec - t.tv_sec) * 1000 + (now.tv_nsec - t.tv_nsec) / 1000000;
}

/* Waits up to wait_ms for output. Returns 1 while the command runs, 0 when it is over. */
static int32_t jc_run_step(int32_t wait_ms, gs_rref out) {
    char buf[8192];
    if (jc_run_sigint || (jc_raw_on && jc_input_cancel())) { jc_run_kill(jc_r.pid); jc_r.cancelled = 1; return 0; }
    /* After EOF, poll ignores the closed fd but still paces deadline and cancellation checks. */
    int r = jc_wait_fd(jc_r.fd, jc_r.fd < 0 && wait_ms < 0 ? 100 : wait_ms);
    if (r > 0) {
        ssize_t n = read(jc_r.fd, buf, sizeof buf);
        if (n > 0) {
            gs_bld_append(out, buf, (size_t)n);
            jc_r.idle_after_exit = 0;
        } else if (n == 0 || errno != EINTR) {
            close(jc_r.fd);
            jc_r.fd = -1;
        }
    } else if (r == 0 && jc_r.reaped) {
        /* The shell exited but a backgrounded grandchild still holds the pipe:
           stop waiting after 300ms of silence instead of blocking until it dies. */
        jc_r.idle_after_exit += wait_ms;
        if (jc_r.idle_after_exit >= 300) return 0;
    }
    if (!jc_r.reaped) {
        pid_t pid = waitpid(jc_r.pid, &jc_r.status, WNOHANG);
        if (pid == jc_r.pid || (pid < 0 && errno == ECHILD)) {
            jc_r.reaped = 1;
            clock_gettime(CLOCK_MONOTONIC, &jc_r.t_exit);
        }
    }
    if (jc_r.fd < 0 && jc_r.reaped) return 0;
    if (jc_r.reaped && jc_ms_since(jc_r.t_exit) > 2000) return 0;   /* a chatty background grandchild: at most 2s after the shell exits */
    if (jc_r.timeout_ms > 0 && jc_ms_since(jc_r.t0) > jc_r.timeout_ms) { jc_run_kill(jc_r.pid); jc_r.timed_out = 1; return 0; }
    return 1;
}

/* Cancels the running command for a caller that reads the keyboard itself. Call jc_run_end next. */
static void jc_run_abort(void) { jc_run_kill(jc_r.pid); jc_r.cancelled = 1; }

/* Cleans up. Returns exit code, 124 on timeout, 130 when the user cancelled. */
static int32_t jc_run_end(gs_rref out) {
    if (jc_r.fd >= 0) close(jc_r.fd);
    signal(SIGINT, jc_r.old_int);
    if (!jc_r.reaped) waitpid(jc_r.pid, &jc_r.status, 0);
    int status = jc_r.status;
    jc_run_pgid = 0;
    jc_run_cancel = jc_r.cancelled;
    if (jc_r.cancelled) { const char *m = "\n[cancelled by user]"; gs_bld_append(out, m, strlen(m)); return 130; }
    if (jc_r.timed_out) return 124;
    if (jc_sb_argv && jc_sb_hint && jc_sb_hint[0] && !(WIFEXITED(status) && WEXITSTATUS(status) == 0)
        && jc_sb_denied((const char *)out.hdr->base + jc_r.out0, (size_t)(out.hdr->len - jc_r.out0)))
        gs_bld_append(out, jc_sb_hint, strlen(jc_sb_hint));
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    return 128 + (WIFSIGNALED(status) ? WTERMSIG(status) : 0);
}

/* All of it in one blocking call. Returns like jc_run_end, or -1 on spawn failure. */
static int32_t jc_run(sl_u8 cmd, sl_u8 cwd, int64_t timeout_ms, gs_rref out) {
    if (jc_run_start(cmd, cwd, timeout_ms, out) != 0) return -1;
    while (jc_run_step(100, out)) {}
    return jc_run_end(out);
}

static void jc_getcwd(gs_rref out) {
    char buf[4096];
    if (getcwd(buf, sizeof buf)) gs_bld_append(out, buf, strlen(buf));
}

/* Local date "YYYY-MM-DD HH:MM TZ" (the same text as `date '+%Y-%m-%d %H:%M %Z'`), without spawning date. */
static void jc_local_date(gs_rref out) {
    time_t t = time(NULL);
    struct tm tm;
    if (!localtime_r(&t, &tm)) return;
    char b[96];
    if (strftime(b, sizeof b, "%Y-%m-%d %H:%M %Z", &tm) > 0) gs_bld_append(out, b, strlen(b));
}

/* "Sysname Machine" (the same text as `uname -sm`), without spawning uname. */
static void jc_uname_sm(gs_rref out) {
    struct utsname u;
    if (uname(&u) != 0) return;
    gs_bld_append(out, u.sysname, strlen(u.sysname));
    gs_bld_append(out, " ", 1);
    gs_bld_append(out, u.machine, strlen(u.machine));
}

/* Appends up to max bytes of the file at path (the first max bytes only: grep does not need the
   rest of a big file). Returns the bytes appended: max when the file is at least max, less at EOF,
   -1 if it cannot be opened. Never reads more than max + 1 byte. */
static int64_t jc_read_prefix(sl_u8 path, int64_t max, gs_rref out) {
    char *p = jc_cstr(path);
    int fd = open(p, O_RDONLY);
    free(p);
    if (fd < 0) return -1;
    char buf[16384];
    int64_t got = 0, want = max < 0 ? 0 : max;
    while (got < want) {
        size_t n = (size_t)((want - got < (int64_t)sizeof buf) ? (want - got) : (int64_t)sizeof buf);
        ssize_t r = read(fd, buf, n);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
        gs_bld_append(out, buf, (size_t)r);
        got += r;
    }
    close(fd);
    return got;
}

/* Replaces `path` in one step: writes a temp file beside it, then rename()s it over the old
   name. No fsync, unlike stdlib `write_file_atomic` (whose F_FULLFSYNC costs ~13-20 ms per
   write on macOS): a crash of this program leaves the old file intact and never a half-written
   one, only a power cut can lose the last write. For state rewritten on every step (session
   history, session meta), where paying a disk flush for each write is not worth it. Returns 1
   on success, 0 on failure (temp removed). The file is private to you (0600): it is created that
   way, so it is never readable by others, even while being written. */
static int32_t jc_write_swap(sl_u8 path, sl_u8 data) {
    static unsigned seq = 0;
    char *p = jc_cstr(path);
    char t[PATH_MAX + 48];
    int n = snprintf(t, sizeof t, "%s.%lx-%x.tmp", p, (unsigned long)getpid(), seq++);
    int ok = n > 0 && n < (int)sizeof t;
    int fd = ok ? open(t, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600) : -1;
    if (fd < 0) { free(p); return 0; }
    const char *d = (const char *)data.data;
    int64_t left = data.len;
    while (ok && left > 0) {
        ssize_t w = write(fd, d, (size_t)left);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) ok = 0; else { d += w; left -= w; }
    }
    if (ok) ok = fchmod(fd, 0600) == 0;   /* a umask cannot loosen it, and an older open file is replaced by a private one */
    if (close(fd) != 0) ok = 0;
    if (ok) ok = rename(t, p) == 0;
    if (!ok) unlink(t);
    free(p);
    return ok ? 1 : 0;
}

static int32_t jc_isatty(int32_t fd) { return isatty(fd); }
/* realpath(3): canonical absolute path (symlinks resolved) into out. 1 on success, 0 if it does not exist. */
static int32_t jc_realpath(sl_u8 path, gs_rref out) {
    char *p = jc_cstr(path); char buf[PATH_MAX];
    char *r = realpath(p, buf); free(p);
    if (!r) return 0;
    gs_bld_append(out, buf, strlen(buf));
    return 1;
}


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
static struct termios jc_raw_termios;
static int jc_stopped_raw = 0;
static void jc_term_signal(int sig) { jc_kill_children(); jc_term_restore_hard(); signal(sig, SIG_DFL); raise(sig); }
/* SIGTERM/SIGHUP also take down our child process groups (bash commands, MCP servers, subagents),
   so killing a jgoose subagent does not orphan what it started. */
static void jc_install_cleanup(void) {
    static int done = 0;
    if (done) return;
    done = 1;
    signal(SIGTERM, jc_term_signal); signal(SIGHUP, jc_term_signal);
}
/* Stopped from outside (kill -TSTP): leave raw mode, stop; on SIGCONT re-enter it. */
static void jc_term_tstp(int sig) {
    (void)sig;
    jc_stopped_raw = jc_raw_on;
    jc_term_restore_hard();
    signal(SIGTSTP, SIG_DFL); raise(SIGTSTP);
}
static void jc_term_cont(int sig) {
    (void)sig;
    signal(SIGTSTP, jc_term_tstp);
    if (jc_stopped_raw) {
        static const char seq[] = "\x1b[?1049h\x1b[?2004h\x1b[6 q";
        ssize_t w = write(1, seq, sizeof seq - 1); (void)w;
        tcsetattr(0, TCSANOW, &jc_raw_termios);
        jc_raw_on = 1; jc_stopped_raw = 0;
    }
}
static int32_t jc_term_raw(int32_t enable) {
    static int hooks = 0;
    if (enable && !hooks) {
        hooks = 1;
        atexit(jc_term_restore_hard);
        signal(SIGTERM, jc_term_signal); signal(SIGHUP, jc_term_signal);
        signal(SIGABRT, jc_term_signal); signal(SIGSEGV, jc_term_signal);
        signal(SIGINT, jc_term_signal); signal(SIGQUIT, jc_term_signal);
        signal(SIGBUS, jc_term_signal); signal(SIGILL, jc_term_signal);
        signal(SIGTRAP, jc_term_signal); signal(SIGFPE, jc_term_signal);
        signal(SIGTSTP, jc_term_tstp); signal(SIGCONT, jc_term_cont);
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
        jc_raw_termios = t;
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
    if (jc_inpos < jc_inlen) return jc_inbuf[jc_inpos++];
    int r = jc_wait_fd(0, timeout_ms < 0 ? -1 : timeout_ms);
    if (r <= 0) return -1;
    ssize_t n = read(0, jc_inbuf, sizeof jc_inbuf);   /* bulk read: a big paste is not one syscall per byte */
    if (n <= 0) return -2;
    jc_inlen = (int)n; jc_inpos = 1;
    return jc_inbuf[0];
}
/* Write bytes straight to fd 1, unbuffered (whole-frame writes). */
static void jc_term_write(sl_u8 s) {
    int64_t off = 0;
    while (off < s.len) { ssize_t n = write(1, s.data + off, (size_t)(s.len - off)); if (n <= 0) break; off += n; }
}

/* ---- Background jobs ---- */
#include <sys/file.h>
#ifdef __linux__
#include <sys/syscall.h>
#endif
/* Closes every descriptor from lo up, except keep (-1: none). */
static void jc_close_from(int lo, int keep) {
#ifdef SYS_close_range
    if ((keep <= lo || syscall(SYS_close_range, (unsigned)lo, (unsigned)keep - 1, 0u) == 0) &&
        syscall(SYS_close_range, (unsigned)(keep < lo ? lo : keep + 1), ~0u, 0u) == 0) return;
#endif
    /* A file opened before the limit was lowered stays open above it, so the limit alone is not enough. */
    long max = sysconf(_SC_OPEN_MAX);
    if (max < 65536) max = 65536;
    if (max > 1 << 20) max = 1 << 20;
    for (int i = lo; i < max; i++) if (i != keep) close(i);
}
/* Starts `/bin/sh -c cmd` in its own session, so it outlives this process and its terminal.
   The one caller starts the jgoose of a background job with it: it gets the provider API keys as every jgoose does.
   Returns its pid, or -1 when the shell could not be started. */
static int32_t jc_spawn_detached(sl_u8 cmd, sl_u8 cwd, sl_u8 log) {
    char *c = jc_cstr(cmd), *d = jc_cstr(cwd), *l = jc_cstr(log);
    int p[2];   /* closed by exec, so the parent reads a byte only when the child failed before that */
    if (jc_pipe(p) != 0) { free(c); free(d); free(l); return -1; }
    int was = jc_pass_keys, nokeys;
    jc_pass_keys = 2;
    char **envp = jc_child_env(&nokeys);
    jc_pass_keys = was;
    int keys = jc_key_fd;
    pid_t pid = nokeys ? -1 : fork();
    if (pid == 0) {
        int up = p[1];
        if (up < 3) { int n = fcntl(up, F_DUPFD, 3); if (n < 0) _exit(127); up = n; }   /* stdin/out/err are replaced below */
        if (setsid() < 0) goto fail;
        signal(SIGINT, SIG_DFL); signal(SIGTERM, SIG_DFL); signal(SIGHUP, SIG_IGN); signal(SIGPIPE, SIG_DFL);
        int in = open("/dev/null", O_RDONLY), out = open(l, O_WRONLY | O_CREAT | O_APPEND, 0600);
        if (in < 0 || out < 0 || chdir(d) != 0) goto fail;
        dup2(in, 0); dup2(out, 1); dup2(out, 2);
        if (up != 3) { if (dup2(up, 3) < 0) goto fail; up = 3; }
        fcntl(up, F_SETFD, FD_CLOEXEC);
        jc_close_from(4, keys);
        execle("/bin/sh", "sh", "-c", c, (char *)NULL, envp);
    fail:
        if (write(up, "x", 1) < 0) {}
        _exit(127);
    }
    free(c); free(d); free(l);
    if (!nokeys) jc_child_env_free(envp);
    close(p[1]);
    char b; ssize_t n = -1;
    if (pid > 0) do n = read(p[0], &b, 1); while (n < 0 && errno == EINTR);
    close(p[0]);
    if (pid > 0 && n != 0) { waitpid(pid, NULL, 0); return -1; }
    return pid > 0 ? (int32_t)pid : -1;
}
/* Children inherit the lock on purpose: a job counts as alive while any of its jgoose processes is. */
static int32_t jc_lock_file(sl_u8 path) {
    char *p = jc_cstr(path);
    int fd = open(p, O_RDWR | O_CREAT, 0600);
    free(p);
    if (fd < 0) return -1;
    if (flock(fd, LOCK_EX | LOCK_NB) != 0) { close(fd); return -1; }
    return fd;
}
/* A lock only this process holds: not inherited by the commands it starts, so a background command cannot keep it.
   Returns the fd, -1 if someone else has the lock, -2 if the file cannot be opened. */
static int32_t jc_lock_file_own(sl_u8 path) {
    char *p = jc_cstr(path);
    int fd = open(p, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    free(p);
    if (fd < 0) return -2;
    if (flock(fd, LOCK_EX | LOCK_NB) != 0) { close(fd); return -1; }
    return fd;
}
static int32_t jc_getpid(void) { return (int32_t)getpid(); }
/* 1 when this user may write to (for a socket: connect to) path */
static int32_t jc_can_write(sl_u8 path) { char *p = jc_cstr(path); int r = access(p, W_OK) == 0; free(p); return r; }
/* permission bits of path (0..0777), -1 when it cannot be read */
static int32_t jc_file_mode(sl_u8 path) { char *p = jc_cstr(path); struct stat st; int r = stat(p, &st) == 0 ? (int)(st.st_mode & 0777) : -1; free(p); return r; }
/* appends text to a file only its owner can read (created 0600, a link is not followed); 1 when all was written */
static int32_t jc_append_private(sl_u8 path, sl_u8 text) {
    char *p = jc_cstr(path);
    int fd = open(p, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    free(p);
    if (fd < 0) return 0;
    fchmod(fd, 0600);
    ssize_t n = write(fd, text.data, (size_t)text.len);
    close(fd);
    return n == (ssize_t)text.len;
}
static void jc_fd_close(int32_t fd) { if (fd > 2) close(fd); }
static void jc_fd_cloexec(int32_t fd) { if (fd > 2) fcntl(fd, F_SETFD, FD_CLOEXEC); }
static void jc_kill_group(int32_t pid) { if (pid > 1) kill(-(pid_t)pid, SIGTERM); }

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
    if (jc_pipe(pin) != 0) return -1;
    if (jc_pipe(pout) != 0) { close(pin[0]); close(pin[1]); return -1; }
    char *c = jc_cstr(cmd), *d = jc_cstr(cwd);
    int nokeys; char **envp = jc_child_env(&nokeys);
    pid_t pid = nokeys ? -1 : fork();
    if (pid < 0) { free(c); free(d); if (!nokeys) jc_child_env_free(envp); close(pin[0]); close(pin[1]); close(pout[0]); close(pout[1]); return -1; }
    if (pid == 0) {
        setpgid(0, 0);
        signal(SIGPIPE, SIG_DFL);   /* not inherited as ignored, see jc_run_start */
        dup2(pin[0], 0); dup2(pout[1], 1);
        if (merge_stderr) dup2(pout[1], 2); else { int dn = open("/dev/null", O_WRONLY); if (dn >= 0) { dup2(dn, 2); close(dn); } }
        close(pin[0]); close(pin[1]); close(pout[0]); close(pout[1]);
        if (d[0]) { if (chdir(d) != 0) _exit(127); }
        execle("/bin/sh", "sh", "-c", c, (char *)NULL, envp);
        _exit(127);
    }
    free(c); free(d); jc_child_env_free(envp);
    setpgid(pid, pid);
    jc_install_cleanup();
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
/* Like jc_proc_write, but gives up after timeout_ms: a child that does not read its stdin cannot block the caller
   for longer. 0 ok, -1 error (e.g. the child closed its stdin), -2 timed out. */
static int32_t jc_proc_write_within(int32_t h, sl_u8 data, int64_t timeout_ms) {
    if (h < 0 || h >= JC_MAXPROCS || !jc_procs[h].pid || jc_procs[h].in_fd < 0) return -1;
    int fd = jc_procs[h].in_fd;
    int fl = fcntl(fd, F_GETFL);
    if (fl < 0 || fcntl(fd, F_SETFL, fl | O_NONBLOCK) != 0) return -1;
    struct timespec t0, t; clock_gettime(CLOCK_MONOTONIC, &t0);
    int64_t off = 0; int32_t rc = 0;
    while (off < data.len) {
        ssize_t n = write(fd, data.data + off, (size_t)(data.len - off));
        if (n > 0) { off += n; continue; }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) { rc = -1; break; }
        clock_gettime(CLOCK_MONOTONIC, &t);
        int64_t left = timeout_ms - ((t.tv_sec - t0.tv_sec) * 1000 + (t.tv_nsec - t0.tv_nsec) / 1000000);
        if (left <= 0) { rc = -2; break; }
        struct pollfd pf = { fd, POLLOUT, 0 };
        poll(&pf, 1, (int)(left > 100 ? 100 : left));
    }
    fcntl(fd, F_SETFL, fl);
    return rc;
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
    int got_eof = 0;
    if (jc_wait_fd(p->out_fd, wait_ms) > 0) {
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
static void jc_kill_children(void) {
    if (jc_run_pgid > 0) jc_run_kill(jc_run_pgid);
    for (int i = 0; i < JC_MAXPROCS; i++) if (jc_procs[i].pid && !jc_procs[i].exited) kill(-jc_procs[i].pid, SIGKILL);
}
/* Asks the child's process group to stop (SIGTERM), so a jgoose child can clean up its own children. */
static void jc_proc_term(int32_t h) { if (h >= 0 && h < JC_MAXPROCS && jc_procs[h].pid && !jc_procs[h].exited) kill(-jc_procs[h].pid, SIGTERM); }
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
#ifdef __APPLE__
#include <mach-o/dyld.h>
static void jc_self_exe(gs_rref out) {
    char buf[4096]; uint32_t n = sizeof buf;
    if (_NSGetExecutablePath(buf, &n) == 0) { char real[4096]; if (realpath(buf, real)) gs_bld_append(out, real, strlen(real)); else gs_bld_append(out, buf, strlen(buf)); }
}
#else
static void jc_self_exe(gs_rref out) {
    char buf[4096];
    ssize_t n = readlink("/proc/self/exe", buf, sizeof buf - 1);
    if (n > 0) gs_bld_append(out, buf, (size_t)n);
}
#endif

/* Run `/bin/sh -c cmd` with stdio inherited (interactive children, cli lane). Exit code, 128+signal, 127 on failure.
   system(3) would hand the provider API keys to an installer or to brew, so this is system(3) with the environment
   of jc_child_env. The signals are the same: Ctrl+C reaches the whole foreground group, and only the child ends by it. */
static int32_t jc_system(sl_u8 cmd) {
    int nokeys; char **envp = jc_child_env(&nokeys);
    if (nokeys) return 127;
    char *c = jc_cstr(cmd);
    struct sigaction ign, oint, oquit;
    sigset_t chld, omask;
    memset(&ign, 0, sizeof ign); ign.sa_handler = SIG_IGN; sigemptyset(&ign.sa_mask);
    sigaction(SIGINT, &ign, &oint); sigaction(SIGQUIT, &ign, &oquit);
    sigemptyset(&chld); sigaddset(&chld, SIGCHLD); sigprocmask(SIG_BLOCK, &chld, &omask);
    int st = -1;
    pid_t pid = fork();
    if (pid == 0) {
        sigaction(SIGINT, &oint, NULL); sigaction(SIGQUIT, &oquit, NULL); sigprocmask(SIG_SETMASK, &omask, NULL);
        execle("/bin/sh", "sh", "-c", c, (char *)NULL, envp);
        _exit(127);
    }
    if (pid > 0) { pid_t r; do r = waitpid(pid, &st, 0); while (r < 0 && errno == EINTR); if (r < 0) st = -1; }
    sigaction(SIGINT, &oint, NULL); sigaction(SIGQUIT, &oquit, NULL); sigprocmask(SIG_SETMASK, &omask, NULL);
    free(c); jc_child_env_free(envp);
    if (st < 0) return 127;
    if (WIFSIGNALED(st)) return 128 + WTERMSIG(st);
    return WEXITSTATUS(st);
}

/* ---- Files below a directory, reached without following a symbolic link ----
   write, edit, multiedit and /undo check the physical path of their target first. A path handed to open() or
   rename() afterwards is resolved a second time, and a folder swapped for a link in between takes the write out
   of the project. So `rel` is walked down from `root` one component at a time with O_NOFOLLOW and the file is
   reached through the fd of its folder: what was checked is what is touched.
   Results: 1 done, 0 no such file, -1 a symbolic link is on the way (the tree changed after the check), -2 any
   other failure. */
#define JC_AT_DIR (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
/* Why `name` in dfd could not be opened (err: the errno of that). */
static int jc_at_why(int dfd, const char *name, int err) {
    struct stat st;
    if (fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 && S_ISLNK(st.st_mode)) return -1;
    return err == ENOENT ? 0 : -2;
}
/* Opens the folder of rel's last component and points *leaf at that component (rel is cut up in place).
   mk: folders that are missing are created. Returns the fd, or -1 with the result in *why. */
static int jc_at_dir(sl_u8 root, sl_u8 rel0, char *rel, int mk, char **leaf, int *why) {
    *why = -2;
    if (rel0.len <= 0 || memchr(rel0.data, 0, (size_t)rel0.len)) return -1;   /* stdlib refuses such a path too */
    char *r = jc_cstr(root);
    int d = open(r, JC_AT_DIR);
    free(r);
    for (char *s = rel; d >= 0;) {
        char *e = strchr(s, '/');
        if (e) *e = 0;
        if (!*s || !strcmp(s, ".") || !strcmp(s, "..")) break;   /* would not stay below root */
        if (!e) { *leaf = s; return d; }
        int n = openat(d, s, JC_AT_DIR);
        if (n < 0 && errno == ENOENT && mk && (mkdirat(d, s, 0777) == 0 || errno == EEXIST)) n = openat(d, s, JC_AT_DIR);
        if (n < 0) *why = jc_at_why(d, s, errno);
        close(d);
        d = n;
        s = e + 1;
    }
    if (d >= 0) close(d);
    return -1;
}
/* Appends the whole file root/rel to out; on a failure, nothing. */
static int32_t jc_at_read(sl_u8 root, sl_u8 rel, gs_rref out) {
    char *p = jc_cstr(rel), *leaf = NULL;
    int why, d = jc_at_dir(root, rel, p, 0, &leaf, &why);
    if (d < 0) { free(p); return why; }
    int fd = openat(d, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) why = jc_at_why(d, leaf, errno);
    close(d);
    free(p);
    if (fd < 0) return why;
    struct stat st;
    size_t cap = fstat(fd, &st) == 0 && st.st_size > 0 ? (size_t)st.st_size + 1 : 65536, len = 0;
    char *buf = (char *)malloc(cap);
    int ok = buf != NULL;
    while (ok) {
        if (len == cap) {
            char *b = (char *)realloc(buf, cap *= 2);
            if (!b) { ok = 0; break; }
            buf = b;
        }
        ssize_t n = read(fd, buf + len, cap - len);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) ok = 0;
        if (n <= 0) break;
        len += (size_t)n;
    }
    close(fd);
    if (ok) gs_bld_append(out, buf, len);
    free(buf);
    return ok ? 1 : -2;
}
static int jc_at_fsync(int fd) {
#ifdef F_FULLFSYNC
    if (fcntl(fd, F_FULLFSYNC) == 0) return 1;
#endif
    return fsync(fd) == 0;
}
/* Replaces root/rel with data in one step, as stdlib `write_file_atomic` does for a path: a new file beside it
   ("<name>.<16 hex digits>.tmp", created only if nothing has that name), given the mode of the file it replaces,
   flushed to the disk and renamed over it; removed again on a failure.
   programs 0: a file that is executable is not replaced (-5). The new file gets its mode from the same look at the
   old one that decides this, so with programs 0 what is written is never executable, whatever happens meanwhile. */
static int32_t jc_at_write_guarded(sl_u8 root, sl_u8 rel, sl_u8 data, int32_t mkdirs, int32_t programs) {
    char *p = jc_cstr(rel), *leaf = NULL;
    int why, d = jc_at_dir(root, rel, p, mkdirs, &leaf, &why);
    if (d < 0) { free(p); return why == 0 ? -2 : why; }
    struct stat st;
    int had = fstatat(d, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0, res = -2;
    char t[NAME_MAX + 1];
    if (had && S_ISLNK(st.st_mode)) res = -1;
    else if (had && !programs && S_ISREG(st.st_mode) && (st.st_mode & 0111)) res = -5;
    else for (int tries = 0; tries < 8; tries++) {
        uint64_t tag = gs_os_random_u64();
        int k = snprintf(t, sizeof t, "%s.%016llx.tmp", leaf, (unsigned long long)tag);
        if (k <= 0 || k >= (int)sizeof t) break;
        int fd = openat(d, t, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0666);
        if (fd < 0 && errno == EEXIST) continue;
        if (fd < 0) break;
        int ok = !had || fchmod(fd, st.st_mode & 0777) == 0;
        const char *b = (const char *)data.data;
        int64_t left = data.len;
        while (ok && left > 0) {
            ssize_t w = write(fd, b, left > (1 << 30) ? (size_t)1 << 30 : (size_t)left);
            if (w < 0 && errno == EINTR) continue;
            ok = w > 0;
            if (ok) { b += w; left -= w; }
        }
        ok = ok && jc_at_fsync(fd);
        if (close(fd) != 0) ok = 0;
        ok = ok && renameat(d, t, d, leaf) == 0;
        if (ok) { jc_at_fsync(d); res = 1; }   /* the rename is on the disk once its folder is; best effort */
        else unlinkat(d, t, 0);
        break;
    }
    close(d);
    free(p);
    return res;
}
static int32_t jc_at_write(sl_u8 root, sl_u8 rel, sl_u8 data, int32_t mkdirs) { return jc_at_write_guarded(root, rel, data, mkdirs, 1); }
/* Removes the file root/rel (not a folder). */
static int32_t jc_at_unlink(sl_u8 root, sl_u8 rel) {
    char *p = jc_cstr(rel), *leaf = NULL;
    int why, d = jc_at_dir(root, rel, p, 0, &leaf, &why);
    if (d < 0) { free(p); return why; }
    struct stat st;
    if (fstatat(d, leaf, &st, AT_SYMLINK_NOFOLLOW) != 0) why = errno == ENOENT ? 0 : -2;
    else if (S_ISLNK(st.st_mode)) why = -1;
    else why = unlinkat(d, leaf, 0) == 0 ? 1 : -2;
    close(d);
    free(p);
    return why;
}

/* ---- Reading a checked path without following a symbolic link (read, grep, glob, ls) ----
   The read-only tools judge the physical path of their target (inside the project, or outside and approved) and
   must then read exactly that. So the path is walked down from "/" one component at a time with O_NOFOLLOW, and
   a folder is listed and its entries are opened through its descriptor, never by a path, which would be resolved
   a second time. Folders on the way are opened for passing through only, as a path lookup passes them: they need
   not be readable.
   An open returns the descriptor, or -1 a symbolic link is on the way (the tree changed after the check),
   -2 a file is there that cannot be opened, -3 nothing is there, -4 a folder is there that cannot be opened. */
#include <dirent.h>
#if defined(O_SEARCH)
#define JC_AT_PASS (O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
#elif defined(O_PATH)
#define JC_AT_PASS (O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
#elif defined(__O_PATH)   /* glibc names it so without _GNU_SOURCE */
#define JC_AT_PASS (__O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
#else
#define JC_AT_PASS JC_AT_DIR
#endif
/* Opens rel (cut up in place) below the open folder d0, for reading. d0 stays open. */
static int jc_fd_walk(int d0, char *rel) {
    int d = d0;
    for (char *s = rel;;) {
        char *e = strchr(s, '/');
        if (e) *e = 0;
        int n = -1, res = -3;
        if (!*s || !strcmp(s, ".") || !strcmp(s, "..")) res = -2;   /* would not stay below d0 */
        else if ((n = openat(d, s, e ? JC_AT_PASS : O_RDONLY | O_NOFOLLOW | O_CLOEXEC)) < 0) {
            struct stat st;
            if (fstatat(d, s, &st, AT_SYMLINK_NOFOLLOW) != 0) res = -3;
            else if (S_ISLNK(st.st_mode)) res = -1;
            else if (!e) res = S_ISDIR(st.st_mode) ? -4 : -2;   /* on the way it is nothing one can pass: -3 */
        }
        if (d != d0) close(d);
        if (n < 0) return res;
        if (!e) return n;
        d = n;
        s = e + 1;
    }
}
/* Opens the file or folder at the absolute path. */
static int32_t jc_at_open(sl_u8 path) {
    if (path.len <= 0 || path.data[0] != '/' || memchr(path.data, 0, (size_t)path.len)) return -3;
    int root = open("/", path.len == 1 ? O_RDONLY | O_CLOEXEC : JC_AT_PASS);
    if (root < 0) return -4;
    if (path.len == 1) return root;
    char *p = jc_cstr(path);
    int fd = jc_fd_walk(root, p + 1);
    close(root);
    free(p);
    return fd;
}
/* Opens the file or folder rel below the open folder dfd. */
static int32_t jc_fd_open(int32_t dfd, sl_u8 rel) {
    if (rel.len <= 0 || memchr(rel.data, 0, (size_t)rel.len)) return -3;
    char *p = jc_cstr(rel);
    int fd = jc_fd_walk(dfd, p);
    free(p);
    return fd;
}
/* 2 a folder, 1 anything else, 0 not an open descriptor. */
static int32_t jc_fd_kind(int32_t fd) {
    struct stat st;
    if (fstat(fd, &st) != 0) return 0;
    return S_ISDIR(st.st_mode) ? 2 : 1;
}
/* Appends what is left to read of fd, at most max bytes (all of it if max < 0). Returns the bytes appended,
   -1 on a read error (a folder is one). */
static int64_t jc_fd_read(int32_t fd, int64_t max, gs_rref out) {
    char buf[65536];
    int64_t got = 0;
    while (max < 0 || got < max) {
        size_t n = (max < 0 || max - got > (int64_t)sizeof buf) ? sizeof buf : (size_t)(max - got);
        ssize_t r = read(fd, buf, n);
        if (r < 0 && errno == EINTR) continue;
        if (r < 0) return -1;
        if (r == 0) break;
        gs_bld_append(out, buf, (size_t)r);
        got += r;
    }
    return got;
}
static int jc_ent_order(const void *a, const void *b) { return strcmp(*(const char *const *)a + 1, *(const char *const *)b + 1); }
/* Appends the entries of the open folder dfd but "." and "..", one line each: a letter for what it is ('d' folder,
   'l' symbolic link, 'L' symbolic link to a folder, 'f' anything else), then its name. In bytewise order of the
   names and without a name that holds a newline, as stdlib `list_dir` lists them. 1 done, 0 failed (nothing
   appended). No entry is opened, and only a link is looked through, to tell 'L' from 'l'. */
static int32_t jc_fd_list(int32_t dfd, gs_rref out) {
    int fd = fcntl(dfd, F_DUPFD_CLOEXEC, 3);
    DIR *d = fd < 0 ? NULL : fdopendir(fd);
    if (!d) { if (fd >= 0) close(fd); return 0; }
    rewinddir(d);   /* the copy shares its position with dfd */
    char *text = NULL;
    size_t len = 0, cap = 0, count = 0;
    int ok = 1;
    for (;;) {
        errno = 0;
        struct dirent *e = readdir(d);
        if (!e) { ok = errno == 0; break; }
        const char *w = e->d_name;
        if (w[0] == '.' && (!w[1] || (w[1] == '.' && !w[2]))) continue;
        size_t n = strlen(w);
        if (memchr(w, '\n', n)) continue;
        struct stat st;
        unsigned char t = e->d_type;
        if (t == DT_UNKNOWN && fstatat(fd, w, &st, AT_SYMLINK_NOFOLLOW) == 0) t = S_ISDIR(st.st_mode) ? DT_DIR : S_ISLNK(st.st_mode) ? DT_LNK : DT_REG;
        char kind = t == DT_DIR ? 'd' : t != DT_LNK ? 'f' : (fstatat(fd, w, &st, 0) == 0 && S_ISDIR(st.st_mode)) ? 'L' : 'l';
        if (len + n + 2 > cap) {
            cap = cap ? cap * 2 : 4096;
            while (cap < len + n + 2) cap *= 2;
            char *grown = (char *)realloc(text, cap);
            if (!grown) { ok = 0; break; }
            text = grown;
        }
        text[len] = kind;
        memcpy(text + len + 1, w, n + 1);
        len += n + 2;
        count++;
    }
    closedir(d);
    const char **v = ok && count ? (const char **)malloc(count * sizeof *v) : NULL;
    if (count && !v) ok = 0;
    if (v) {
        size_t i = 0;
        for (size_t at = 0; at < len; at += strlen(text + at) + 1) v[i++] = text + at;
        qsort(v, count, sizeof *v, jc_ent_order);
        for (i = 0; i < count; i++) {
            gs_bld_append(out, v[i], strlen(v[i]));
            gs_bld_append(out, "\n", 1);
        }
        free(v);
    }
    free(text);
    return ok ? 1 : 0;
}
#endif
