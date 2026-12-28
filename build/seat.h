/* A small seatd-compatible server, so Wayland compositors (through libseat) can
 * ask sl-drm for the screen. One client at a time. */
struct seat_ops {
  void (*acquire)(void);               /* a client wants the screen: let go of it */
  int (*open_device)(const char *path); /* returns an fd, or -1 with errno set */
  void (*close_device)(int fd);        /* revoke and close an fd from open_device */
  void (*release)(void);               /* the client is gone: take the screen back */
  void (*pause_device)(int fd);        /* revoke, but keep it open */
  void (*resume_device)(int fd);
};
int seat_listen(const char *path, const struct seat_ops *ops);
void seat_pollfds(int fds[2]); /* listener and client, -1 when unused */
void seat_handle(void);        /* call when either is readable */
int seat_active(void);
void seat_pause(void);         /* take the screen back for a while, keeping the client */
void seat_resume(void);
void seat_evict(void);         /* kill the client and take everything back */
void seat_close(void);
