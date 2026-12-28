/* sl-passwd: read a password on stdin, print its SHA-512 crypt hash. */
#define _GNU_SOURCE
#include <crypt.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(void) {
  static const char set[] = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
  unsigned char rnd[16];
  char pw[256], salt[20] = "$6$";
  if (!fgets(pw, sizeof pw, stdin) || getentropy(rnd, sizeof rnd)) return 1;
  pw[strcspn(pw, "\n")] = 0;
  for (int i = 0; i < 16; i++) salt[3 + i] = set[rnd[i] % 64];
  char *hash = crypt(pw, salt);
  if (!hash || strlen(hash) < 20) return 1;
  puts(hash);
  return 0;
}
