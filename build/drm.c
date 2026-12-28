/* sl-drm-bin: probe | fill SECONDS | steal PID SECONDS | tty ... Raw KMS ioctls, no libdrm. */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <drm/drm.h>
#include <drm/drm_mode.h>
#include "kms.h"

#define P(x) ((uint64_t)(uintptr_t)(x))
#define MAX 64

static int io(int fd, unsigned long req, void *arg, const char *what) {
  int r = ioctl(fd, req, arg);
  if (r) perror(what);
  return r;
}

struct screen { uint32_t conn, crtc; struct drm_mode_modeinfo mode; };

/* List connectors; pick the built-in panel if there is one, and a CRTC for it. */
static int find_screen(int fd, struct screen *s) {
  uint32_t crtcs[MAX], conns[MAX];
  struct drm_mode_card_res res = {0};
  if (io(fd, DRM_IOCTL_MODE_GETRESOURCES, &res, "resources")) return -1;
  if (res.count_crtcs > MAX || res.count_connectors > MAX) return -1;
  res.count_fbs = res.count_encoders = 0;
  res.crtc_id_ptr = P(crtcs);
  res.connector_id_ptr = P(conns);
  if (io(fd, DRM_IOCTL_MODE_GETRESOURCES, &res, "resources")) return -1;
  int found = -1, have_panel = 0;
  for (unsigned i = 0; i < res.count_connectors; i++) {
    static struct drm_mode_modeinfo modes[512];
    uint32_t encs[MAX], props[512];
    uint64_t vals[512];
    struct drm_mode_get_connector c = {.connector_id = conns[i]};
    if (io(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c, "connector")) continue;
    if (c.count_modes > 512 || c.count_encoders > MAX || c.count_props > 512) continue;
    c.modes_ptr = P(modes);
    c.encoders_ptr = P(encs);
    c.props_ptr = P(props);
    c.prop_values_ptr = P(vals);
    if (io(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c, "connector")) continue;
    printf("connector %u type %u %s, %u modes\n", c.connector_id, c.connector_type,
           c.connection == 1 ? "connected" : "disconnected", c.count_modes);
    for (unsigned m = 0; m < c.count_modes; m++)
      printf("  mode %ux%u@%u\n", modes[m].hdisplay, modes[m].vdisplay, modes[m].vrefresh);
    /* virtual and writeback connectors report "connected" but light nothing */
    if (c.connector_type == DRM_MODE_CONNECTOR_VIRTUAL ||
        c.connector_type == 18 /* writeback */) continue;
    int panel = c.connector_type == DRM_MODE_CONNECTOR_DSI ||
                c.connector_type == DRM_MODE_CONNECTOR_eDP ||
                c.connector_type == DRM_MODE_CONNECTOR_LVDS;
    if (have_panel || (found == 0 && !panel) || c.connection != 1 || !c.count_modes) continue;
    for (unsigned e = 0; e < c.count_encoders; e++) {
      struct drm_mode_get_encoder enc = {.encoder_id = c.encoder_id ? c.encoder_id : encs[e]};
      if (io(fd, DRM_IOCTL_MODE_GETENCODER, &enc, "encoder")) continue;
      for (unsigned k = 0; k < res.count_crtcs; k++)
        if (enc.crtc_id ? enc.crtc_id == crtcs[k] : (enc.possible_crtcs >> k) & 1) {
          s->conn = c.connector_id;
          s->crtc = crtcs[k];
          s->mode = modes[0];
          found = 0;
          have_panel = panel;
          e = c.count_encoders; /* done with this connector */
          break;
        }
    }
  }
  if (!found) printf("using connector %u, crtc %u, %ux%u\n", s->conn, s->crtc,
                     s->mode.hdisplay, s->mode.vdisplay);
  return found;
}

/* Qualcomm planes keep private settings from the last client. A scaler left
 * over from Android makes SETCRTC fail with "Invalid argument". Zero them. */
static void reset_plane(int fd, uint32_t plane) {
  uint32_t ids[128];
  uint64_t vals[128];
  struct drm_mode_obj_get_properties list = {.obj_id = plane, .obj_type = DRM_MODE_OBJECT_PLANE,
      .props_ptr = P(ids), .prop_values_ptr = P(vals), .count_props = 128};
  if (io(fd, DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &list, "plane properties")) return;
  for (unsigned i = 0; i < list.count_props && i < 128; i++) {
    struct drm_mode_get_property info = {.prop_id = ids[i]};
    if (ioctl(fd, DRM_IOCTL_MODE_GETPROPERTY, &info)) continue;
    if (strcmp(info.name, "scaler_v2") && strcmp(info.name, "excl_rect_v1") &&
        strcmp(info.name, "csc_v1")) continue;
    struct drm_mode_obj_set_property zero = {.value = 0, .prop_id = ids[i], .obj_id = plane,
                                             .obj_type = DRM_MODE_OBJECT_PLANE};
    if (ioctl(fd, DRM_IOCTL_MODE_OBJ_SETPROPERTY, &zero))
      printf("plane %u: could not reset %s: %s\n", plane, info.name, strerror(errno));
  }
}

/* Turn off other layers on our CRTC so they don't cover the picture, then
 * reset every plane that no other CRTC is using. */
static void clear_planes(int fd, uint32_t crtc) {
  uint32_t ids[256];
  struct drm_set_client_cap cap = {DRM_CLIENT_CAP_UNIVERSAL_PLANES, 1};
  ioctl(fd, DRM_IOCTL_SET_CLIENT_CAP, &cap);
  struct drm_mode_get_plane_res res = {.plane_id_ptr = P(ids), .count_planes = 256};
  if (io(fd, DRM_IOCTL_MODE_GETPLANERESOURCES, &res, "planes")) return;
  for (unsigned i = 0; i < res.count_planes && i < 256; i++) {
    struct drm_mode_get_plane p = {.plane_id = ids[i]};
    if (ioctl(fd, DRM_IOCTL_MODE_GETPLANE, &p) || (p.crtc_id && p.crtc_id != crtc)) continue;
    if (p.crtc_id) {
      struct drm_mode_set_plane off = {.plane_id = ids[i]};
      io(fd, DRM_IOCTL_MODE_SETPLANE, &off, "disable plane");
    }
    reset_plane(fd, ids[i]);
  }
}

/* What kms_close needs to undo kms_open. */
static struct {
  int fd;
  struct screen screen;
  struct drm_mode_create_dumb buf;
  struct drm_mode_fb_cmd fb;
  struct drm_mode_crtc old;
} cur;

/* Put a buffer of ours on the screen. fd must hold DRM master. */
static int show(int fd, struct kms *k) {
  struct screen *s = &cur.screen;
  cur.fd = fd;
  if (find_screen(fd, s)) return 1;
  cur.buf = (struct drm_mode_create_dumb){.width = s->mode.hdisplay, .height = s->mode.vdisplay, .bpp = 32};
  if (io(fd, DRM_IOCTL_MODE_CREATE_DUMB, &cur.buf, "create buffer")) return 1;
  struct drm_mode_map_dumb m = {.handle = cur.buf.handle};
  if (io(fd, DRM_IOCTL_MODE_MAP_DUMB, &m, "map buffer")) return 1;
  uint32_t *px = mmap(0, cur.buf.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, m.offset);
  if (px == MAP_FAILED) { perror("mmap"); return 1; }
  memset(px, 0, cur.buf.size);
  cur.fb = (struct drm_mode_fb_cmd){.width = cur.buf.width, .height = cur.buf.height,
      .pitch = cur.buf.pitch, .bpp = 32, .depth = 24, .handle = cur.buf.handle};
  if (io(fd, DRM_IOCTL_MODE_ADDFB, &cur.fb, "add framebuffer")) return 1;
  cur.old = (struct drm_mode_crtc){.crtc_id = s->crtc};
  io(fd, DRM_IOCTL_MODE_GETCRTC, &cur.old, "get crtc");
  /* keep the refresh rate already in use, if any */
  if (cur.old.mode_valid && cur.old.mode.hdisplay == s->mode.hdisplay &&
      cur.old.mode.vdisplay == s->mode.vdisplay)
    s->mode = cur.old.mode;
  clear_planes(fd, s->crtc);
  struct drm_mode_crtc set = {.crtc_id = s->crtc, .fb_id = cur.fb.fb_id, .mode = s->mode,
                              .mode_valid = 1, .set_connectors_ptr = P(&s->conn),
                              .count_connectors = 1};
  if (io(fd, DRM_IOCTL_MODE_SETCRTC, &set, "SETCRTC")) return 1;
  k->px = px;
  k->w = cur.buf.width;
  k->h = cur.buf.height;
  k->stride = cur.buf.pitch / 4;
  puts("the screen is ours");
  kms_flush(k);
  return 0;
}

void kms_flush(struct kms *k) {
  (void)k;
  struct drm_mode_fb_dirty_cmd dirty = {.fb_id = cur.fb.fb_id};
  ioctl(cur.fd, DRM_IOCTL_MODE_DIRTYFB, &dirty); /* command-mode panels */
}

void kms_pause(void) {
  io(cur.fd, DRM_IOCTL_DROP_MASTER, 0, "DROP_MASTER");
}

int kms_resume(struct kms *k) {
  if (io(cur.fd, DRM_IOCTL_SET_MASTER, 0, "SET_MASTER")) return 1;
  clear_planes(cur.fd, cur.screen.crtc);
  struct drm_mode_crtc set = {.crtc_id = cur.screen.crtc, .fb_id = cur.fb.fb_id,
                              .mode = cur.screen.mode, .mode_valid = 1,
                              .set_connectors_ptr = P(&cur.screen.conn), .count_connectors = 1};
  if (io(cur.fd, DRM_IOCTL_MODE_SETCRTC, &set, "SETCRTC")) return 1;
  kms_flush(k);
  return 0;
}

void kms_close(struct kms *k) {
  if (cur.old.fb_id) {
    cur.old.set_connectors_ptr = P(&cur.screen.conn);
    cur.old.count_connectors = 1;
    io(cur.fd, DRM_IOCTL_MODE_SETCRTC, &cur.old, "restore crtc");
  }
  ioctl(cur.fd, DRM_IOCTL_MODE_RMFB, &cur.fb.fb_id);
  munmap(k->px, cur.buf.size);
  struct drm_mode_destroy_dumb gone = {.handle = cur.buf.handle};
  ioctl(cur.fd, DRM_IOCTL_MODE_DESTROY_DUMB, &gone);
  if (k->stolen_pid) kill(k->stolen_pid, SIGCONT);
}

static int fill(struct kms *k, int seconds) {
  for (int y = 0; y < k->h; y++)
    for (int x = 0; x < k->w; x++) k->px[y * k->stride + x] = 0x0000b894; /* teal */
  kms_flush(k);
  sleep(seconds);
  kms_close(k);
  return 0;
}

/* Duplicate PID's open handle on card0; it shares that process's master rights. */
static int steal_fd(int pid) {
  char dir[64], path[320], link[64];
  snprintf(dir, sizeof dir, "/proc/%d/fd", pid);
  DIR *d = opendir(dir);
  if (!d) { perror(dir); return -1; }
  int pidfd = syscall(434 /* pidfd_open */, pid, 0), got = -1;
  struct dirent *e;
  while (pidfd >= 0 && got < 0 && (e = readdir(d))) {
    snprintf(path, sizeof path, "%s/%s", dir, e->d_name);
    ssize_t n = readlink(path, link, sizeof link - 1);
    if (n < 0) continue;
    link[n] = 0;
    if (!strcmp(link, "/dev/dri/card0"))
      got = syscall(438 /* pidfd_getfd */, pidfd, atoi(e->d_name), 0);
  }
  if (got < 0) perror("could not take the handle");
  closedir(d);
  return got;
}

int kms_open(struct kms *k, int pid) {
  memset(k, 0, sizeof *k);
  if (pid) {
    int fd = steal_fd(pid);
    if (fd < 0) return 1;
    kill(pid, SIGSTOP); /* don't let two drivers fight */
    if (show(fd, k)) { kill(pid, SIGCONT); return 1; }
    k->stolen_pid = pid;
    return 0;
  }
  int fd = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
  if (fd < 0) { perror("/dev/dri/card0"); return 1; }
  if (io(fd, DRM_IOCTL_SET_MASTER, 0, "SET_MASTER (someone else holds the screen?)")) return 1;
  return show(fd, k);
}

int main(int argc, char **argv) {
  setvbuf(stdout, 0, _IOLBF, 0);
  const char *cmd = argc > 1 ? argv[1] : "";
  struct kms k;
  if (!strcmp(cmd, "tty")) return tty_main(argc - 1, argv + 1);
  if (!strcmp(cmd, "touch")) return touch_main(argc - 1, argv + 1);
  if (!strcmp(cmd, "steal") && argc == 4)
    return kms_open(&k, atoi(argv[2])) ? 1 : fill(&k, atoi(argv[3]));
  if (!strcmp(cmd, "fill") && argc == 3)
    return kms_open(&k, 0) ? 1 : fill(&k, atoi(argv[2]));
  if (!strcmp(cmd, "probe")) {
    int fd = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
    if (fd < 0) { perror("/dev/dri/card0"); return 1; }
    struct screen s;
    ioctl(fd, DRM_IOCTL_DROP_MASTER, 0); /* never keep control while probing */
    return find_screen(fd, &s) != 0;
  }
  fputs("usage: sl-drm-bin probe | fill SECONDS | steal PID SECONDS |\n"
        "       tty keys|ssh|both|buttons SECONDS [PID] | touch SECONDS [PID]\n", stderr);
  return 2;
}
