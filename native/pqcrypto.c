/* jgoose post-quantum crypto: ML-KEM-768, ML-DSA-65, AES-256-GCM, HKDF-SHA256, SHA-256.
   Plain C API (see pqcrypto.h). Needs OpenSSL >= 3.5. With an older OpenSSL (or none) every
   function returns -1 and pq_available() returns 0, so builds and tests still pass. */
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <errno.h>

#if defined(__has_include)
#  if __has_include(<openssl/opensslv.h>)
#    include <openssl/opensslv.h>
#  endif
#endif
#if defined(OPENSSL_VERSION_NUMBER) && OPENSSL_VERSION_NUMBER >= 0x30500000L && !defined(LIBRESSL_VERSION_NUMBER)
#  define JC_PQ 1
#  include <openssl/evp.h>
#  include <openssl/rand.h>
#  include <openssl/kdf.h>
#  include <openssl/core_names.h>
#  include <openssl/params.h>
#else
#  define JC_PQ 0
#endif

/* Private-file helpers, independent of OpenSSL. */
/* Creates a folder private to you (0700), or tightens an existing one. The folder is opened first and checked through
   that handle: it must be a folder you own, and with follow == 0 a symlink in the last part of the path is refused, so a
   planted link cannot make this change the mode of some other folder. -1 when the folder cannot be made private. */
int pq_mkdir_private(const char *path, int follow) {
    if (mkdir(path, 0700) != 0 && errno != EEXIST) return -1;
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (follow ? 0 : O_NOFOLLOW));
    if (fd < 0) return -1;
    struct stat st;
    int ok = fstat(fd, &st) == 0 && S_ISDIR(st.st_mode) && st.st_uid == geteuid();
    if (ok && (st.st_mode & 0777) != 0700) ok = fchmod(fd, 0700) == 0;
    close(fd);
    return ok ? 0 : -1;
}
int pq_write_private(const char *path, const uint8_t *d, size_t n) {
    unlink(path);
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_TRUNC, 0600);
    if (fd < 0) return -1;
    size_t off = 0;
    while (off < n) { ssize_t w = write(fd, d + off, n - off); if (w <= 0) { close(fd); return -1; } off += (size_t)w; }
    fchmod(fd, 0600);
    return close(fd) == 0 ? 0 : -1;
}
int pq_file_mode(const char *path) { struct stat st; if (stat(path, &st) != 0) return -1; return (int)(st.st_mode & 0777); }

#if JC_PQ
int pq_available(void) {
    EVP_PKEY_CTX *c = EVP_PKEY_CTX_new_from_name(NULL, "ML-KEM-768", NULL);
    if (!c) return 0; EVP_PKEY_CTX_free(c);
    c = EVP_PKEY_CTX_new_from_name(NULL, "ML-DSA-65", NULL);
    if (!c) return 0; EVP_PKEY_CTX_free(c);
    return 1;
}

int pq_random(uint8_t *out, size_t n) { return RAND_bytes(out, (int)n) == 1 ? 0 : -1; }

int pq_sha256(const uint8_t *d, size_t n, uint8_t out[32]) {
    unsigned int len = 32;
    return EVP_Digest(d, n, out, &len, EVP_sha256(), NULL) == 1 ? 0 : -1;
}

int pq_keygen(const char *alg, uint8_t *pub, size_t *publen, uint8_t *priv, size_t *privlen) {
    EVP_PKEY *k = EVP_PKEY_Q_keygen(NULL, NULL, alg);
    if (!k) return -1;
    int ok = EVP_PKEY_get_raw_public_key(k, pub, publen) == 1 && EVP_PKEY_get_raw_private_key(k, priv, privlen) == 1;
    EVP_PKEY_free(k);
    return ok ? 0 : -1;
}

static EVP_PKEY *pq_priv(const char *alg, const uint8_t *p, size_t n) { return EVP_PKEY_new_raw_private_key_ex(NULL, alg, NULL, p, n); }
static EVP_PKEY *pq_pub(const char *alg, const uint8_t *p, size_t n) { return EVP_PKEY_new_raw_public_key_ex(NULL, alg, NULL, p, n); }

int pq_kem_encap(const uint8_t *pub, size_t publen, uint8_t *ct, size_t *ctlen, uint8_t ss[32]) {
    EVP_PKEY *k = pq_pub("ML-KEM-768", pub, publen); if (!k) return -1;
    EVP_PKEY_CTX *c = EVP_PKEY_CTX_new_from_pkey(NULL, k, NULL);
    size_t sl = 32;
    int ok = c && EVP_PKEY_encapsulate_init(c, NULL) == 1 && EVP_PKEY_encapsulate(c, ct, ctlen, ss, &sl) == 1 && sl == 32;
    EVP_PKEY_CTX_free(c); EVP_PKEY_free(k);
    return ok ? 0 : -1;
}

int pq_kem_decap(const uint8_t *priv, size_t privlen, const uint8_t *ct, size_t ctlen, uint8_t ss[32]) {
    EVP_PKEY *k = pq_priv("ML-KEM-768", priv, privlen); if (!k) return -1;
    EVP_PKEY_CTX *c = EVP_PKEY_CTX_new_from_pkey(NULL, k, NULL);
    size_t sl = 32;
    int ok = c && EVP_PKEY_decapsulate_init(c, NULL) == 1 && EVP_PKEY_decapsulate(c, ss, &sl, ct, ctlen) == 1 && sl == 32;
    EVP_PKEY_CTX_free(c); EVP_PKEY_free(k);
    return ok ? 0 : -1;
}

int pq_sign(const uint8_t *priv, size_t privlen, const uint8_t *m, size_t n, uint8_t *sig, size_t *siglen) {
    EVP_PKEY *k = pq_priv("ML-DSA-65", priv, privlen); if (!k) return -1;
    EVP_MD_CTX *c = EVP_MD_CTX_new();
    int ok = c && EVP_DigestSignInit_ex(c, NULL, NULL, NULL, NULL, k, NULL) == 1 && EVP_DigestSign(c, sig, siglen, m, n) == 1;
    EVP_MD_CTX_free(c); EVP_PKEY_free(k);
    return ok ? 0 : -1;
}

int pq_verify(const uint8_t *pub, size_t publen, const uint8_t *m, size_t n, const uint8_t *sig, size_t siglen) {
    EVP_PKEY *k = pq_pub("ML-DSA-65", pub, publen); if (!k) return -1;
    EVP_MD_CTX *c = EVP_MD_CTX_new();
    int ok = c && EVP_DigestVerifyInit_ex(c, NULL, NULL, NULL, NULL, k, NULL) == 1 && EVP_DigestVerify(c, sig, siglen, m, n) == 1;
    EVP_MD_CTX_free(c); EVP_PKEY_free(k);
    return ok ? 0 : -1;
}

int pq_hkdf(const uint8_t *ikm, size_t ikmlen, const uint8_t *salt, size_t saltlen,
            const uint8_t *info, size_t infolen, uint8_t *out, size_t outlen) {
    EVP_KDF *kdf = EVP_KDF_fetch(NULL, "HKDF", NULL); if (!kdf) return -1;
    EVP_KDF_CTX *c = EVP_KDF_CTX_new(kdf); EVP_KDF_free(kdf); if (!c) return -1;
    OSSL_PARAM ps[5], *p = ps;
    *p++ = OSSL_PARAM_construct_utf8_string(OSSL_KDF_PARAM_DIGEST, "SHA256", 0);
    *p++ = OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_KEY, (void *)ikm, ikmlen);
    *p++ = OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_SALT, (void *)salt, saltlen);
    *p++ = OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_INFO, (void *)info, infolen);
    *p = OSSL_PARAM_construct_end();
    int ok = EVP_KDF_derive(c, out, outlen, ps) == 1;
    EVP_KDF_CTX_free(c);
    return ok ? 0 : -1;
}

/* out = ciphertext || 16-byte tag (len pt+16). */
int pq_aead_seal(const uint8_t key[32], const uint8_t iv[12], const uint8_t *aad, size_t aadlen,
                 const uint8_t *pt, size_t ptlen, uint8_t *out) {
    EVP_CIPHER_CTX *c = EVP_CIPHER_CTX_new(); if (!c) return -1;
    int l = 0, ok = EVP_EncryptInit_ex(c, EVP_aes_256_gcm(), NULL, key, iv) == 1
        && (aadlen == 0 || EVP_EncryptUpdate(c, NULL, &l, aad, (int)aadlen) == 1)
        && EVP_EncryptUpdate(c, out, &l, pt, (int)ptlen) == 1
        && EVP_EncryptFinal_ex(c, out + l, &l) == 1
        && EVP_CIPHER_CTX_ctrl(c, EVP_CTRL_GCM_GET_TAG, 16, out + ptlen) == 1;
    EVP_CIPHER_CTX_free(c);
    return ok ? 0 : -1;
}

/* in = ciphertext || tag; out gets inlen-16 bytes. -1 on auth failure. */
int pq_aead_open(const uint8_t key[32], const uint8_t iv[12], const uint8_t *aad, size_t aadlen,
                 const uint8_t *in, size_t inlen, uint8_t *out) {
    if (inlen < 16) return -1;
    size_t n = inlen - 16;
    EVP_CIPHER_CTX *c = EVP_CIPHER_CTX_new(); if (!c) return -1;
    int l = 0, ok = EVP_DecryptInit_ex(c, EVP_aes_256_gcm(), NULL, key, iv) == 1
        && (aadlen == 0 || EVP_DecryptUpdate(c, NULL, &l, aad, (int)aadlen) == 1)
        && EVP_DecryptUpdate(c, out, &l, in, (int)n) == 1
        && EVP_CIPHER_CTX_ctrl(c, EVP_CTRL_GCM_SET_TAG, 16, (void *)(in + n)) == 1
        && EVP_DecryptFinal_ex(c, out + l, &l) == 1;
    EVP_CIPHER_CTX_free(c);
    if (!ok) memset(out, 0, n);
    return ok ? 0 : -1;
}

#else  /* no OpenSSL >= 3.5: report unavailable */
int pq_available(void) { return 0; }
int pq_random(uint8_t *o, size_t n) { (void)o; (void)n; return -1; }
int pq_sha256(const uint8_t *d, size_t n, uint8_t o[32]) { (void)d; (void)n; (void)o; return -1; }
int pq_keygen(const char *a, uint8_t *p, size_t *pl, uint8_t *s, size_t *sl) { (void)a; (void)p; (void)pl; (void)s; (void)sl; return -1; }
int pq_kem_encap(const uint8_t *p, size_t pl, uint8_t *c, size_t *cl, uint8_t s[32]) { (void)p; (void)pl; (void)c; (void)cl; (void)s; return -1; }
int pq_kem_decap(const uint8_t *p, size_t pl, const uint8_t *c, size_t cl, uint8_t s[32]) { (void)p; (void)pl; (void)c; (void)cl; (void)s; return -1; }
int pq_sign(const uint8_t *p, size_t pl, const uint8_t *m, size_t n, uint8_t *s, size_t *sl) { (void)p; (void)pl; (void)m; (void)n; (void)s; (void)sl; return -1; }
int pq_verify(const uint8_t *p, size_t pl, const uint8_t *m, size_t n, const uint8_t *s, size_t sl) { (void)p; (void)pl; (void)m; (void)n; (void)s; (void)sl; return -1; }
int pq_hkdf(const uint8_t *a, size_t al, const uint8_t *b, size_t bl, const uint8_t *c, size_t cl, uint8_t *o, size_t ol) { (void)a; (void)al; (void)b; (void)bl; (void)c; (void)cl; (void)o; (void)ol; return -1; }
int pq_aead_seal(const uint8_t k[32], const uint8_t iv[12], const uint8_t *a, size_t al, const uint8_t *p, size_t pl, uint8_t *o) { (void)k; (void)iv; (void)a; (void)al; (void)p; (void)pl; (void)o; return -1; }
int pq_aead_open(const uint8_t k[32], const uint8_t iv[12], const uint8_t *a, size_t al, const uint8_t *i, size_t il, uint8_t *o) { (void)k; (void)iv; (void)a; (void)al; (void)i; (void)il; (void)o; return -1; }
#endif
