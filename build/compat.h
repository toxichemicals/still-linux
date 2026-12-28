/* Android has no /etc/passwd, so answer user lookups ourselves. */
#include <sys/types.h>
#include <pwd.h>
struct passwd *sl_getpwnam(const char *);
struct passwd *sl_getpwuid(uid_t);
#define getpwnam sl_getpwnam
#define getpwuid sl_getpwuid
