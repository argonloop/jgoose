/* Goose-facing wrappers for native/pqcrypto.c (included via c_headers after the Goose types
   sl_u8 {data,len} and gs_rref/gs_bld_append exist). Return 0 ok, -1 failure/unavailable. */
#ifndef JGOOSE_PQCRYPTO_H
#define JGOOSE_PQCRYPTO_H
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

int pq_available(void);
int pq_random(uint8_t *out, size_t n);
int pq_sha256(const uint8_t *d, size_t n, uint8_t out[32]);
int pq_keygen(const char *alg, uint8_t *pub, size_t *publen, uint8_t *priv, size_t *privlen);
int pq_kem_encap(const uint8_t *pub, size_t publen, uint8_t *ct, size_t *ctlen, uint8_t ss[32]);
int pq_kem_decap(const uint8_t *priv, size_t privlen, const uint8_t *ct, size_t ctlen, uint8_t ss[32]);
int pq_sign(const uint8_t *priv, size_t privlen, const uint8_t *m, size_t n, uint8_t *sig, size_t *siglen);
int pq_verify(const uint8_t *pub, size_t publen, const uint8_t *m, size_t n, const uint8_t *sig, size_t siglen);
int pq_hkdf(const uint8_t *ikm, size_t ikmlen, const uint8_t *salt, size_t saltlen, const uint8_t *info, size_t infolen, uint8_t *out, size_t outlen);
int pq_aead_seal(const uint8_t key[32], const uint8_t iv[12], const uint8_t *aad, size_t aadlen, const uint8_t *pt, size_t ptlen, uint8_t *out);
int pq_aead_open(const uint8_t key[32], const uint8_t iv[12], const uint8_t *aad, size_t aadlen, const uint8_t *in, size_t inlen, uint8_t *out);
int pq_mkdir_private(const char *path, int follow);
int pq_write_private(const char *path, const uint8_t *d, size_t n);
int pq_file_mode(const char *path);

static char *jc_pq_cstr(sl_u8 s) { char *c = (char *)malloc(s.len + 1); memcpy(c, s.data, s.len); c[s.len] = 0; return c; }

static int32_t jc_pq_available(void) { return pq_available(); }
static int32_t jc_pq_sha256(sl_u8 d, gs_rref out) {
    uint8_t h[32]; if (pq_sha256((const uint8_t *)d.data, d.len, h) != 0) return -1;
    gs_bld_append(out, h, 32); return 0;
}
/* alg: "ML-KEM-768" or "ML-DSA-65" */
static int32_t jc_pq_keygen(sl_u8 alg, gs_rref pub, gs_rref priv) {
    uint8_t p[4096], s[8192]; size_t pl = sizeof p, sl = sizeof s;
    char *a = jc_pq_cstr(alg); int r = pq_keygen(a, p, &pl, s, &sl); free(a);
    if (r != 0) return -1;
    gs_bld_append(pub, p, pl); gs_bld_append(priv, s, sl);
    memset(s, 0, sizeof s); return 0;
}
static int32_t jc_pq_sign(sl_u8 priv, sl_u8 msg, gs_rref sig) {
    uint8_t s[8192]; size_t sl = sizeof s;
    if (pq_sign((const uint8_t *)priv.data, priv.len, (const uint8_t *)msg.data, msg.len, s, &sl) != 0) return -1;
    gs_bld_append(sig, s, sl); return 0;
}
static int32_t jc_pq_verify(sl_u8 pub, sl_u8 msg, sl_u8 sig) {
    return pq_verify((const uint8_t *)pub.data, pub.len, (const uint8_t *)msg.data, msg.len, (const uint8_t *)sig.data, sig.len);
}
static int32_t jc_pq_mkdir_private(sl_u8 path, int32_t follow) { char *p = jc_pq_cstr(path); int r = pq_mkdir_private(p, follow); free(p); return r; }
static int32_t jc_pq_write_private(sl_u8 path, sl_u8 d) { char *p = jc_pq_cstr(path); int r = pq_write_private(p, (const uint8_t *)d.data, d.len); free(p); return r; }
static int32_t jc_pq_file_mode(sl_u8 path) { char *p = jc_pq_cstr(path); int r = pq_file_mode(p); free(p); return r; }

/* Sealed blob, version 1:
   "JGPQE1" | u16 BE kem_ct_len | ML-KEM-768 ciphertext | 12-byte IV | AES-256-GCM(ct || tag)
   key = HKDF-SHA256(ikm = KEM shared secret, salt = IV, info = "jgoose-session-v1").
   AAD = every header byte before the AES ciphertext (magic, length, KEM ciphertext, IV). */
#define JC_PQE_MAGIC "JGPQE1"
static void jc_pq_key(const uint8_t ss[32], const uint8_t iv[12], uint8_t key[32], int *ok) {
    static const char info[] = "jgoose-session-v1";
    *ok = pq_hkdf(ss, 32, iv, 12, (const uint8_t *)info, sizeof info - 1, key, 32) == 0;
}
static int32_t jc_pq_seal(sl_u8 kem_pub, sl_u8 pt, gs_rref out) {
    uint8_t ct[2048], ss[32], iv[12], key[32]; size_t cl = sizeof ct; int ok = 0;
    if (pq_kem_encap((const uint8_t *)kem_pub.data, kem_pub.len, ct, &cl, ss) != 0) return -1;
    if (pq_random(iv, 12) != 0) return -1;
    jc_pq_key(ss, iv, key, &ok); memset(ss, 0, 32); if (!ok) return -1;
    size_t hl = 6 + 2 + cl + 12;
    uint8_t *buf = (uint8_t *)malloc(hl + pt.len + 16);
    memcpy(buf, JC_PQE_MAGIC, 6); buf[6] = (uint8_t)(cl >> 8); buf[7] = (uint8_t)cl;
    memcpy(buf + 8, ct, cl); memcpy(buf + 8 + cl, iv, 12);
    int r = pq_aead_seal(key, iv, buf, hl, (const uint8_t *)pt.data, pt.len, buf + hl);
    memset(key, 0, 32);
    if (r == 0) gs_bld_append(out, buf, hl + pt.len + 16);
    free(buf); return r;
}
/* -2 not a sealed blob, -1 wrong key / tampered / unavailable. */
static int32_t jc_pq_open(sl_u8 kem_priv, sl_u8 blob, gs_rref out) {
    const uint8_t *b = (const uint8_t *)blob.data;
    if (blob.len < 8 || memcmp(b, JC_PQE_MAGIC, 6) != 0) return -2;
    size_t cl = ((size_t)b[6] << 8) | b[7], hl = 8 + cl + 12;
    if (blob.len < hl + 16) return -1;
    uint8_t ss[32], key[32]; int ok = 0;
    if (pq_kem_decap((const uint8_t *)kem_priv.data, kem_priv.len, b + 8, cl, ss) != 0) return -1;
    jc_pq_key(ss, b + 8 + cl, key, &ok); memset(ss, 0, 32); if (!ok) return -1;
    size_t n = blob.len - hl - 16;
    uint8_t *pt = (uint8_t *)malloc(n + 1);
    int r = pq_aead_open(key, b + 8 + cl, b, hl, b + hl, blob.len - hl, pt);
    memset(key, 0, 32);
    if (r == 0) gs_bld_append(out, pt, n);
    memset(pt, 0, n); free(pt); return r;
}
#endif
