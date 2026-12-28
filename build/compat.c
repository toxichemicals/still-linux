#include <pwd.h>
#include <stddef.h>
#include <string.h>
#include <sys/types.h>

/* "*" = no usable password ("!" would mark the account locked, blocking keys too). */
static struct passwd users[] = {
  { "root", "*", 0, 0, "root", "/data/adb/still-linux/root", "/system/bin/sh" },
  { "sshd", "*", 9999, 9999, "sshd", "/data/adb/still-linux/empty", "/system/bin/false" },
};

struct passwd *sl_getpwnam(const char *name) {
  for (int i = 0; i < 2; i++)
    if (!strcmp(name, users[i].pw_name)) return &users[i];
  return NULL;
}

struct passwd *sl_getpwuid(uid_t uid) {
  for (int i = 0; i < 2; i++)
    if (uid == users[i].pw_uid) return &users[i];
  return NULL;
}
