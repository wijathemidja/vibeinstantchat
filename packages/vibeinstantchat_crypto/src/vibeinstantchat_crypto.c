// Thin exported surface over the vendored libraries. No crypto lives here.
#define MLK_CONFIG_PARAMETER_SET 1024
#define MLK_CONFIG_NO_RANDOMIZED_API
#include "third_party/mlkem/mlkem_native.h"
#include "third_party/monocypher/monocypher.h"
#include <stdlib.h>
#include <time.h>

#if defined(_WIN32)
#define EXPORT __declspec(dllexport)
#else
#define EXPORT __attribute__((visibility("default"))) __attribute__((used))
#endif

#define KEM(sym) PQCP_MLKEM_NATIVE_MLKEM1024_##sym

EXPORT int mc_kem_keypair(uint8_t *pk, uint8_t *sk, const uint8_t *coins64) {
  return KEM(keypair_derand)(pk, sk, coins64);
}

EXPORT int mc_kem_encaps(uint8_t *ct, uint8_t *ss, const uint8_t *pk,
                         const uint8_t *coins32) {
  return KEM(enc_derand)(ct, ss, pk, coins32);
}

EXPORT int mc_kem_decaps(uint8_t *ss, const uint8_t *ct, const uint8_t *sk) {
  return KEM(dec)(ss, ct, sk);
}

EXPORT void mc_blake2b(uint8_t *out, size_t out_len, const uint8_t *key,
                       size_t key_len, const uint8_t *msg, size_t msg_len) {
  crypto_blake2b_keyed(out, out_len, key, key_len, msg, msg_len);
}

EXPORT void mc_aead_lock(uint8_t *ct, uint8_t *mac, const uint8_t *key,
                         const uint8_t *nonce24, const uint8_t *ad,
                         size_t ad_len, const uint8_t *pt, size_t len) {
  crypto_aead_lock(ct, mac, key, nonce24, ad, ad_len, pt, len);
}

EXPORT int mc_aead_unlock(uint8_t *pt, const uint8_t *mac, const uint8_t *key,
                          const uint8_t *nonce24, const uint8_t *ad,
                          size_t ad_len, const uint8_t *ct, size_t len) {
  return crypto_aead_unlock(pt, mac, key, nonce24, ad, ad_len, ct, len);
}

EXPORT int mc_argon2id(uint8_t *out32, const uint8_t *pass, uint32_t pass_len,
                       const uint8_t *salt, uint32_t salt_len, uint32_t blocks,
                       uint32_t passes) {
  void *work = malloc((size_t)blocks * 1024);
  if (!work) return -1;
  crypto_argon2_config cfg = {CRYPTO_ARGON2_ID, blocks, passes, 1};
  crypto_argon2_inputs in = {pass, salt, pass_len, salt_len};
  crypto_argon2(out32, 32, work, cfg, in, crypto_argon2_no_extras);
  free(work);  // crypto_argon2 wipes its work area.
  return 0;
}

// Milliseconds since the phone started, including sleep. Unlike the date, the
// person holding the phone cannot change it.
EXPORT int64_t mc_uptime_ms(void) {
#if defined(__APPLE__)
  const clockid_t clock = CLOCK_MONOTONIC_RAW;
#else
  const clockid_t clock = CLOCK_BOOTTIME;
#endif
  struct timespec t;
  if (clock_gettime(clock, &t) != 0) return 0;
  return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

EXPORT int mc_equal(const uint8_t *a, const uint8_t *b, size_t len) {
  uint8_t d = 0;
  for (size_t i = 0; i < len; i++) d |= (uint8_t)(a[i] ^ b[i]);
  return d == 0;
}

EXPORT void mc_wipe(uint8_t *p, size_t len) { crypto_wipe(p, len); }
