#pragma once
/* The part of NaCl's crypto_box that Prospero's remote protocol uses. */
int nacl_keypair(unsigned char *public_key, unsigned char *secret_key);
int nacl_public_key(unsigned char *public_key, const unsigned char *secret_key);
int nacl_shared(unsigned char *key, const unsigned char *public_key, const unsigned char *secret_key);
/* Both buffers are `count` bytes; the first 32 are padding, as in NaCl's C interface. */
int nacl_seal(unsigned char *out, const unsigned char *in, unsigned long long count, const unsigned char *nonce, const unsigned char *key);
int nacl_open(unsigned char *out, const unsigned char *in, unsigned long long count, const unsigned char *nonce, const unsigned char *key);
