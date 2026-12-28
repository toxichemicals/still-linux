/* seatd's wire protocol (see seatd's include/protocol.h). */
#define _GNU_SOURCE
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include "seat.h"

enum { OPEN_SEAT = 1, CLOSE_SEAT, OPEN_DEVICE, CLOSE_DEVICE, DISABLE_SEAT, SWITCH_SESSION, PING };
#define SERVER(x) ((x) + 0x8000)
enum { SEAT_OPENED = 1, SEAT_CLOSED, DEVICE_OPENED, DEVICE_CLOSED, DISABLE, ENABLE, PONG,
       SESSION_SWITCHED, SEAT_DISABLED };
#define FAILED 0xffff
#define MAXFD 128

struct header { uint16_t opcode, size; };

static const struct seat_ops *ops;
static int server = -1, client = -1, seated, paused, acked;
static pid_t peer;
static int held[MAXFD]; /* device id is the index; value is fd + 1 */
static char in[4096], pidfile[128], sockpath[108];
static size_t have;

/* fd >= 0 is passed along with the message */
static void put(uint16_t opcode, const void *body, uint16_t size, int fd) {
  char out[64];
  struct header h = {opcode, size};
  memcpy(out, &h, sizeof h);
  if (size) memcpy(out + sizeof h, body, size);
  struct iovec io = {out, sizeof h + size};
  union { char buf[CMSG_SPACE(sizeof(int))]; struct cmsghdr align; } ctl;
  struct msghdr m = {.msg_iov = &io, .msg_iovlen = 1};
  if (fd >= 0) {
    memset(&ctl, 0, sizeof ctl);
    m.msg_control = ctl.buf;
    m.msg_controllen = sizeof ctl.buf;
    struct cmsghdr *c = CMSG_FIRSTHDR(&m);
    c->cmsg_level = SOL_SOCKET;
    c->cmsg_type = SCM_RIGHTS;
    c->cmsg_len = CMSG_LEN(sizeof fd);
    memcpy(CMSG_DATA(c), &fd, sizeof fd);
  }
  if (sendmsg(client, &m, MSG_NOSIGNAL | MSG_DONTWAIT) < 0) perror("seat: send");
}
static void fail(int error) { put(FAILED, &error, sizeof error, -1); }

static void relinquish(void) { /* take back everything the client had */
  for (int i = 0; i < MAXFD; i++)
    if (held[i]) { ops->close_device(held[i] - 1); held[i] = 0; }
  paused = 0;
  if (seated) { seated = 0; ops->release(); }
}

static void drop(void) {
  if (client < 0) return;
  relinquish();
  close(client);
  client = -1;
  have = 0;
  unlink(pidfile);
}

static void message(int opcode, const char *body, size_t size) {
  if (opcode == PING) { put(SERVER(PONG), NULL, 0, -1); return; }
  if (opcode == OPEN_SEAT && !seated) {
    static const char name[] = "seat0";
    char reply[2 + sizeof name];
    uint16_t len = sizeof name;
    memcpy(reply, &len, 2);
    memcpy(reply + 2, name, sizeof name);
    seated = 1;
    ops->acquire();
    put(SERVER(SEAT_OPENED), reply, sizeof reply, -1);
    put(SERVER(ENABLE), NULL, 0, -1);
    return;
  }
  if (!seated) { drop(); return; }
  switch (opcode) {
    case OPEN_DEVICE: {
      uint16_t len;
      if (size < 3) { fail(EINVAL); return; }
      memcpy(&len, body, 2);
      if (len != size - 2 || body[size - 1]) { fail(EINVAL); return; }
      int id = 0;
      while (id < MAXFD && held[id]) id++;
      if (id == MAXFD) { fail(EMFILE); return; }
      if (paused) { fail(EPERM); return; }
      int fd = ops->open_device(body + 2);
      if (fd < 0) { fail(errno); return; }
      held[id] = fd + 1;
      put(SERVER(DEVICE_OPENED), &id, sizeof id, fd);
      return;
    }
    case CLOSE_DEVICE: {
      int id;
      if (size != sizeof id) { fail(EINVAL); return; }
      memcpy(&id, body, sizeof id);
      if (id < 0 || id >= MAXFD || !held[id]) { fail(EBADF); return; }
      ops->close_device(held[id] - 1);
      held[id] = 0;
      put(SERVER(DEVICE_CLOSED), NULL, 0, -1);
      return;
    }
    case CLOSE_SEAT:
      relinquish();
      put(SERVER(SEAT_CLOSED), NULL, 0, -1); /* the client hangs up once it has this */
      return;
    case DISABLE_SEAT: acked = 1; put(SERVER(SEAT_DISABLED), NULL, 0, -1); return;
    case SWITCH_SESSION: put(SERVER(SESSION_SWITCHED), NULL, 0, -1); return;
    default: drop();
  }
}

static void readable(void) {
  ssize_t n = recv(client, in + have, sizeof in - have, MSG_DONTWAIT);
  if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
  if (n <= 0) { drop(); return; }
  have += n;
  while (client >= 0 && have >= sizeof(struct header)) {
    struct header h;
    memcpy(&h, in, sizeof h);
    size_t whole = sizeof h + h.size;
    if (whole > sizeof in) { drop(); return; }
    if (have < whole) return;
    message(h.opcode, in + sizeof h, h.size);
    if (client < 0) return;
    memmove(in, in + whole, have -= whole);
  }
}

int seat_listen(const char *path, const struct seat_ops *o) {
  struct sockaddr_un a = {.sun_family = AF_UNIX};
  if (strlen(path) >= sizeof a.sun_path) return -1;
  strcpy(a.sun_path, path);
  strcpy(sockpath, path);
  snprintf(pidfile, sizeof pidfile, "%s.client", path);
  ops = o;
  server = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
  if (server < 0) return -1;
  unlink(path);
  mode_t old = umask(0177); /* root only */
  int r = bind(server, (struct sockaddr *)&a, sizeof a);
  umask(old);
  if (r || listen(server, 1)) { close(server); server = -1; return -1; }
  return 0;
}

void seat_pollfds(int fds[2]) { fds[0] = server; fds[1] = client; }
int seat_active(void) { return seated; }

void seat_handle(void) {
  if (client >= 0) readable();
  if (server < 0) return;
  int fd = accept4(server, NULL, NULL, SOCK_CLOEXEC);
  if (fd < 0) return;
  if (client >= 0) { close(fd); return; } /* someone already has the screen */
  struct ucred who;
  socklen_t len = sizeof who;
  if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &who, &len) || who.uid != 0) { close(fd); return; }
  client = fd;
  peer = who.pid;
  /* so the backup watchdog can kill it if we die */
  FILE *f = fopen(pidfile, "w");
  if (f) { fprintf(f, "%d\n", (int)peer); fclose(f); }
}

/* what seatd does on a VT switch: compositors already know how to handle it */
void seat_pause(void) {
  if (!seated || paused) return;
  paused = 1;
  acked = 0;
  put(SERVER(DISABLE), NULL, 0, -1);
  for (int i = 0; i < 20 && client >= 0 && !acked; i++) { /* give it a second or so */
    struct pollfd p = {client, POLLIN, 0};
    if (poll(&p, 1, 50) > 0) readable();
  }
  for (int i = 0; i < MAXFD; i++) /* take it back even if it did not answer */
    if (held[i]) ops->pause_device(held[i] - 1);
}

void seat_resume(void) {
  if (!seated || !paused) return;
  paused = 0;
  for (int i = 0; i < MAXFD; i++)
    if (held[i]) ops->resume_device(held[i] - 1);
  put(SERVER(ENABLE), NULL, 0, -1);
}

void seat_evict(void) {
  if (client < 0) return;
  pid_t victim = peer;
  kill(victim, SIGTERM);
  drop(); /* revokes the screen even if it ignores the signal */
  usleep(500000);
  kill(victim, SIGKILL);
}

void seat_close(void) {
  seat_evict();
  if (server >= 0) { close(server); server = -1; unlink(sockpath); }
}
