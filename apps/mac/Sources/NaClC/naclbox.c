#include <stdlib.h>
#include "include/naclbox.h"
#include "tweetnacl.h"

void randombytes(unsigned char *out, unsigned long long count) { arc4random_buf(out, count); }

int nacl_keypair(unsigned char *p, unsigned char *s) { return crypto_box_keypair(p, s); }
int nacl_public_key(unsigned char *p, const unsigned char *s) { return crypto_scalarmult_base(p, s); }
int nacl_shared(unsigned char *k, const unsigned char *p, const unsigned char *s) { return crypto_box_beforenm(k, p, s); }
int nacl_seal(unsigned char *out, const unsigned char *in, unsigned long long n, const unsigned char *nonce, const unsigned char *k) { return crypto_box_afternm(out, in, n, nonce, k); }
int nacl_open(unsigned char *out, const unsigned char *in, unsigned long long n, const unsigned char *nonce, const unsigned char *k) { return crypto_box_open_afternm(out, in, n, nonce, k); }
