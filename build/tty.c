/* sl-drm-bin tty MODE SECONDS [PID]: a shell on the bare screen.
 * MODE: keys (attached keyboard), ssh (the calling terminal), both, buttons.
 * SECONDS 0 means no limit. PID is the composer to steal the screen from.
 * Holding both volume buttons for 2 seconds always quits.
 * Also here: the touch test, which shares the drawing code. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/magic.h>
#include <poll.h>
#include <limits.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <sys/wait.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <vterm.h>
#include "font.h" /* generated: FONT_W, FONT_H, font[] */
#include <drm/drm.h>
#include "kms.h"
#include "seat.h"

#define SEAT_DIR "/dev/still-linux"
#define SEAT_SOCK SEAT_DIR "/seatd.sock"

static float font_scale = 2.0f;
#define CW ((int)(FONT_W * font_scale + 0.5f))
#define CH ((int)(FONT_H * font_scale + 0.5f))
#define OSK_SCALE 2.0f
#define KCW ((int)(FONT_W * OSK_SCALE + 0.5f))
#define KCH ((int)(FONT_H * OSK_SCALE + 0.5f))
#define TOP 120 /* stay clear of the camera hole and rounded corners */
#define BOTTOM 48
#define SIDE 10
#define MAXDEV 24

static struct kms k;
static VTerm *vt;
static VTermScreen *screen;
static VTermPos cursor;
static int master = -1, rows, cols, dirty = 1, cursor_shown = 1;
static int pinch_active;
static int pinch_base_distance;
static float pinch_start_scale;
static int wifi_up, route_up, internet_state = -1, storage_up, slnet_up;
static pid_t ping_pid = -1;
static long ping_deadline, next_ping;
static volatile sig_atomic_t quit;

static void on_signal(int sig) { (void)sig; quit = 1; }

static long now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000L + t.tv_nsec / 1000000;
}

static void send_pty(const char *s, size_t n) {
  while (n) {
    ssize_t w = write(master, s, n);
    if (w <= 0) { if (errno == EINTR) continue; return; }
    s += w; n -= w;
  }
}
static void send_str(const char *s) { send_pty(s, strlen(s)); }

/* ---- drawing ---- */

static int glyph(uint32_t c) { /* index into font[], or -1 */
  int lo = 0, hi = sizeof font / sizeof *font - 1;
  while (lo <= hi) {
    int mid = (lo + hi) / 2;
    if (font[mid].code == c) return mid;
    if (font[mid].code < c) lo = mid + 1; else hi = mid - 1;
  }
  return c == '?' ? -1 : glyph('?');
}

/* span is 2 for a character that takes two cells */
static void blit(int x0, int y0, uint32_t c, uint32_t fg, uint32_t bg, int span, float scale) {
  int g = c && c != ' ' ? glyph(c) : -1;
  int ink = g < 0 ? 0 : (font[g].wide ? 2 : 1) * FONT_W; /* columns the glyph has */
  int w = (int)(FONT_W * scale + 0.5f);
  int h = (int)(FONT_H * scale + 0.5f);
  for (int y = 0; y < h; y++) {
    uint32_t *line = k.px + (size_t)(y0 + y) * k.stride + x0;
    int sy = (int)(y / scale);
    unsigned bits = g < 0 ? 0 : font[g].row[sy];
    for (int x = 0; x < w * span; x++) {
      int sx = (int)(x / scale);
      line[x] = sx < ink && bits & (0x80000000u >> sx) ? fg : bg;
    }
  }
}

static void draw_char(int col, int row, uint32_t c, uint32_t fg, uint32_t bg, int span) {
  blit(SIDE + col * CW, TOP + row * CH, c, fg, bg, span, font_scale);
}

static uint32_t rgb(VTermColor c) {
  vterm_screen_convert_color_to_rgb(screen, &c);
  return c.rgb.red << 16 | c.rgb.green << 8 | c.rgb.blue;
}

/* The menu driven by the phone's buttons. Power opens it in every mode. */
enum { CLOSE, TYPE, KILL, OSK, SCREENSHOT, COPYLOGS, EXIT, REBOOT, POWEROFF };
static struct { const char *label; int action; const char *input; } menu[] = {
  {"Close menu", CLOSE, NULL},
  {"Show system (uname -a)", TYPE, "uname -a\n"},
  {"Show date", TYPE, "date\n"},
  {"Network diagnostics", TYPE, "sl-ctl net status\n"},
  {"Capture screenshot", SCREENSHOT, NULL},
  {"Copy Bash and SL logs", COPYLOGS, NULL},
  {"List / (ls /)", TYPE, "ls /\n"},
  {"Memory (free -h)", TYPE, "free -h\n"},
  {"Kernel log (dmesg | tail)", TYPE, "dmesg | tail -n 20\n"},
  {"Press Enter", TYPE, "\r"},
  {"Press Ctrl-C", TYPE, "\003"},
  {"Clear screen", TYPE, "clear\n"},
  {"Kill compositor", KILL, NULL},
  {"Enable onscreen keyboard", OSK, NULL},
  {"Bail out of TTY", EXIT, NULL},
  {"Reboot", REBOOT, NULL},
  {"Power off", POWEROFF, NULL},
};
#define ITEMS (int)(sizeof menu / sizeof *menu)
static int menu_open, menu_at, confirm, osk_on;
static char notice[128];

/* While a compositor runs, typing into the hidden shell is no use. */
static int shown(int i) {
  if (menu[i].action == TYPE) return !seat_active();
  if (menu[i].action == KILL) return seat_active();
  if (menu[i].action == OSK) return !seat_active();
  return 1;
}

static void draw_text(int row, const char *s, uint32_t fg, uint32_t bg) {
  int col = 0;
  for (; *s && col < cols; s++, col++) draw_char(col, row, (unsigned char)*s, fg, bg, 1);
  for (; col < cols; col++) draw_char(col, row, ' ', fg, bg, 1);
}

static void draw_status_word(const char *s, int *x, uint32_t fg) {
  const float scale = 1.0f;
  for (; *s; s++, *x += (int)(FONT_W * scale + 0.5f))
    blit(*x, 52, (unsigned char)*s, fg, 0x101820, 1, scale);
}

static int interface_up(void) {
  char text[32];
  FILE *f = fopen("/sys/class/net/wlan0/operstate", "r");
  if (f) {
    if (fgets(text, sizeof(text), f)) {
      text[strcspn(text, "\r\n")] = 0;
      fclose(f);
      if (!strcmp(text, "up")) return 1;
    } else fclose(f);
  }
  f = fopen("/sys/class/net/wlan0/carrier", "r");
  if (!f) return 0;
  int up = fgets(text, sizeof(text), f) && text[0] == '1';
  fclose(f);
  return up;
}

static int default_route_up(void) {
  FILE *f = fopen("/proc/net/route", "r");
  if (!f) return 0;
  char line[256];
  fgets(line, sizeof(line), f);
  int found = 0;
  while (fgets(line, sizeof(line), f)) {
    char iface[64];
    unsigned long dest, gateway;
    unsigned flags;
    if (sscanf(line, "%63s %lx %lx %x", iface, &dest, &gateway, &flags) == 4 &&
        dest == 0 && (flags & 1)) { found = 1; break; }
  }
  fclose(f);
  return found;
}

static int shared_storage_up(void) {
  struct statfs fs;
  if (statfs("/sdcard/Download", &fs) != 0) return 0;
  /* Android shared storage is exposed as FUSE, or sdcardfs on older builds. */
  if ((unsigned long)fs.f_type != (unsigned long)FUSE_SUPER_MAGIC &&
      (unsigned long)fs.f_type != 0x5dca2df5UL) return 0;
  return access("/sdcard/Download", W_OK) == 0 ? 1 : 2;
}

static int slnet_running(void) {
  FILE *f = fopen("/dev/still-linux-net/guardian.pid", "r");
  if (!f) return 0;
  int pid = 0;
  if (fscanf(f, "%d", &pid) != 1 || pid <= 1) { fclose(f); return 0; }
  fclose(f);
  if (kill((pid_t)pid, 0) != 0) return 0;
  char path[64], cmdline[512];
  snprintf(path, sizeof(path), "/proc/%d/cmdline", pid);
  f = fopen(path, "r");
  if (!f) return 0;
  size_t n = fread(cmdline, 1, sizeof(cmdline) - 1, f);
  fclose(f);
  for (size_t i = 0; i < n; i++) if (!cmdline[i]) cmdline[i] = ' ';
  cmdline[n] = 0;
  return strstr(cmdline, "ctl.sh") != NULL && strstr(cmdline, "daemon") != NULL;
}

static void start_ping_probe(void) {
  ping_pid = fork();
  if (ping_pid != 0) return;
  int nullfd = open("/dev/null", O_RDWR);
  if (nullfd >= 0) { dup2(nullfd, 0); dup2(nullfd, 1); dup2(nullfd, 2); if (nullfd > 2) close(nullfd); }
  execl("/system/bin/ping", "ping", "-c", "1", "-W", "2", "9.9.9.9", (char *)NULL);
  execl("/system/bin/toybox", "toybox", "ping", "-c", "1", "-W", "2", "9.9.9.9", (char *)NULL);
  _exit(127);
}

static void update_status(long now) {
  wifi_up = interface_up();
  route_up = default_route_up();
  storage_up = shared_storage_up();
  slnet_up = slnet_running();
  int changed = 0;
  static int old_wifi = -2, old_route = -2, old_storage = -2, old_slnet = -2, old_internet = -2;
  if (wifi_up != old_wifi || route_up != old_route || storage_up != old_storage || slnet_up != old_slnet) changed = 1;
  old_wifi = wifi_up; old_route = route_up; old_storage = storage_up;
  old_slnet = slnet_up;

  if (!route_up) {
    if (ping_pid > 0) { kill(ping_pid, SIGTERM); waitpid(ping_pid, NULL, 0); ping_pid = -1; }
    internet_state = 0;
    next_ping = now + 10000;
  } else if (ping_pid > 0) {
    int status;
    pid_t done = waitpid(ping_pid, &status, WNOHANG);
    if (done == ping_pid) {
      internet_state = WIFEXITED(status) && WEXITSTATUS(status) == 0;
      ping_pid = -1;
      next_ping = now + 10000;
    } else if (now >= ping_deadline) {
      kill(ping_pid, SIGTERM); waitpid(ping_pid, NULL, 0); ping_pid = -1;
      internet_state = 0;
      next_ping = now + 10000;
    }
  } else if (now >= next_ping) {
    start_ping_probe();
    if (ping_pid > 0) ping_deadline = now + 3000;
    next_ping = now + 10000;
    internet_state = -1;
  }
  if (internet_state != old_internet) changed = 1;
  old_internet = internet_state;
  if (changed) dirty = 1;
}

static void draw_status_bar(void) {
  for (int y = 42; y < 80; y++) {
    uint32_t *line = k.px + (size_t)y * k.stride;
    for (int x = 0; x < 310 && x < k.w; x++) line[x] = 0x101820;
    for (int x = k.w - 340 > 0 ? k.w - 340 : 0; x < k.w; x++) line[x] = 0x101820;
  }
  int x = 14;
  draw_status_word("WIFI:", &x, 0xb7c7d7);
  x += 8;
  draw_status_word(wifi_up ? "UP" : "DOWN", &x, wifi_up ? 0x48d597 : 0xff6b6b);
  x += 16;
  draw_status_word("ROUTE:", &x, 0xb7c7d7);
  x += 8;
  draw_status_word(route_up ? "UP" : "DOWN", &x, route_up ? 0x48d597 : 0xff6b6b);

  const char *net = internet_state < 0 ? "CHECK" : internet_state ? "OK" : "LOST";
  const char *sd = storage_up == 1 ? "OK" : storage_up == 2 ? "LOCKED" : "LOST";
  const char *slnet = slnet_up ? "RUNNING" : "DEAD";
  int right_width = (int)(strlen("INTERNET:") + 1 + strlen(net) + 3 + strlen("SD:") + 1 + strlen(sd) +
                          2 + strlen("SL-NET:") + 1 + strlen(slnet)) * FONT_W;
  x = k.w - right_width - 14;
  draw_status_word("INTERNET:", &x, 0xb7c7d7);
  x += 8;
  draw_status_word(net, &x, internet_state < 0 ? 0xffc857 : internet_state ? 0x48d597 : 0xff6b6b);
  x += 24;
  draw_status_word("SD:", &x, 0xb7c7d7);
  x += 8;
  draw_status_word(sd, &x, storage_up == 1 ? 0x48d597 : storage_up == 2 ? 0xffc857 : 0xff6b6b);
  x += 16;
  draw_status_word("SL-NET:", &x, 0xb7c7d7);
  x += 8;
  draw_status_word(slnet, &x, slnet_up ? 0x48d597 : 0xff6b6b);
}

/* ---- onscreen keyboard: layout and drawing ---- */

#define OSK_ROWS 6
#define OSK_KEY_H (k.h / 18)
#define OSK_Y (k.h - BOTTOM - OSK_ROWS * OSK_KEY_H)

/* keys are separated by spaces */
static const char *const layers[2][OSK_ROWS] = {
  {"Esc Tab Ctrl Alt Left Down Up Right", "1 2 3 4 5 6 7 8 9 0", "q w e r t y u i o p",
   "a s d f g h j k l", "Shift z x c v b n m Bksp", "?123 , Space . Enter"},
  {"Esc Tab Ctrl Alt Left Down Up Right", "! @ # $ % ^ & * ( )", "~ ` - _ = + [ ] { }",
   "| \\ ; : ' \" < > ? /", "Shift z x c v b n m Bksp", "abc , Space . Enter"},
};
static struct { char label[6]; int x, y, w, held; } keys[64];
static int nkeys, layer, shift, ctrl, alt; /* shift: 1 next key, 2 locked */

static int tenths(const char *l) { /* width of a key */
  if (!strcmp(l, "Space")) return 45;
  if (!strcmp(l, "Enter")) return 20;
  if (!strcmp(l, "Shift") || !strcmp(l, "Bksp") || !strcmp(l, "?123") || !strcmp(l, "abc")) return 15;
  return 10;
}

static void build_keys(void) {
  nkeys = 0;
  for (int row = 0; row < OSK_ROWS; row++) {
    char line[64], *save;
    int total = 0, at = 0, first = nkeys;
    snprintf(line, sizeof line, "%s", layers[layer][row]);
    for (char *l = strtok_r(line, " ", &save); l; l = strtok_r(NULL, " ", &save), nkeys++) {
      snprintf(keys[nkeys].label, sizeof keys[nkeys].label, "%s", l);
      keys[nkeys].held = 0;
      total += tenths(l);
    }
    for (int i = first; i < nkeys; i++) {
      int w = tenths(keys[i].label);
      keys[i].x = SIDE + (k.w - 2 * SIDE) * at / total;
      keys[i].w = (k.w - 2 * SIDE) * (at + w) / total - (keys[i].x - SIDE);
      keys[i].y = OSK_Y + row * OSK_KEY_H;
      at += w;
    }
  }
}

static void draw_keys(void) {
  for (int i = 0; i < nkeys; i++) {
    const char *l = keys[i].label;
    int on = keys[i].held || (shift && !strcmp(l, "Shift")) || (ctrl && !strcmp(l, "Ctrl")) ||
             (alt && !strcmp(l, "Alt"));
    uint32_t bg = on ? 0x00b894 : 0x303030;
    for (int y = keys[i].y + 3; y < keys[i].y + OSK_KEY_H - 3; y++)
      for (int x = keys[i].x + 3; x < keys[i].x + keys[i].w - 3; x++)
        k.px[(size_t)y * k.stride + x] = bg;
    int len = strlen(l), x = keys[i].x + (keys[i].w - len * KCW) / 2;
    for (int j = 0; j < len; j++) {
      char c = l[j];
      if (shift && len == 1 && c >= 'a' && c <= 'z') c -= 32;
      blit(x + j * KCW, keys[i].y + (OSK_KEY_H - KCH) / 2, c, 0xffffff, bg, 1, OSK_SCALE);
    }
  }
}

static void redraw(void) {
  for (int row = 0; row < rows; row++)
    for (int col = 0; col < cols; col++) {
      VTermScreenCell cell;
      VTermPos pos = {row, col};
      vterm_screen_get_cell(screen, pos, &cell);
      if (cell.chars[0] == (uint32_t)-1) continue; /* second half of a wide one */
      uint32_t fg = rgb(cell.fg), bg = rgb(cell.bg);
      int invert = cell.attrs.reverse ^
                   (cursor_shown && row == cursor.row && col == cursor.col);
      draw_char(col, row, cell.chars[0], invert ? bg : fg, invert ? fg : bg,
                cell.width == 2 && col + 1 < cols ? 2 : 1);
    }
  /* in the bottom margin, so it covers none of the terminal */
  draw_status_bar();
  if (osk_on) draw_keys();
  else draw_text(rows, notice[0] ? notice : "Power: menu | pinch font | hold both vol: quit", 0x00b894, 0);
  if (menu_open) {
    draw_text(0, " Volume: move    Power: select", 0, 0x00b894);
    for (int i = 0, row = 1; i < ITEMS; i++) {
      if (!shown(i)) continue;
      char label[64];
      snprintf(label, sizeof label, "%s%s", menu[i].label,
               i == menu_at && confirm ? " - Power again to confirm" : "");
      draw_text(row++, label, i == menu_at ? 0 : 0xffffff, i == menu_at ? 0xffffff : 0x303030);
    }
  }
  kms_flush(&k);
}

static int damage(VTermRect r, void *u) { (void)r; (void)u; dirty = 1; return 1; }
static int move_cursor(VTermPos p, VTermPos old, int visible, void *u) {
  (void)old; (void)u;
  cursor = p; cursor_shown = visible; dirty = 1;
  return 1;
}
static const VTermScreenCallbacks callbacks = {.damage = damage, .movecursor = move_cursor};
/* replies to terminal queries go back to the program */
static int mute; /* set while the SSH terminal will answer queries itself */
static void reply(const char *s, size_t n, void *u) { (void)u; if (!mute) send_pty(s, n); }

/* ---- input devices ---- */

#define FINGERS 10
struct finger { int x, y, fresh, down, key; }; /* key: index + 1 of the key held */
static struct {
  int fd, num, keyboard;
  int touch, slots, slot, xmin, xmax, ymin, ymax;
  struct finger finger[FINGERS];
} dev[MAXDEV];
static int ndev;

static int has(const unsigned long *bits, int code) {
  return bits[code / (8 * sizeof *bits)] >> (code % (8 * sizeof *bits)) & 1;
}

/* Open new input devices: keyboards if wanted, and always the phone buttons. */
static void scan_input(int want_keyboard) {
  for (int n = 0; n < 64 && ndev < MAXDEV; n++) {
    int i = 0;
    while (i < ndev && dev[i].num != n) i++;
    if (i < ndev) continue;
    char path[32];
    snprintf(path, sizeof path, "/dev/input/event%d", n);
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) continue;
    unsigned long bits[KEY_CNT / (8 * sizeof(long)) + 1] = {0};
    ioctl(fd, EVIOCGBIT(EV_KEY, sizeof bits), bits);
    int keyboard = has(bits, KEY_A) && has(bits, KEY_ENTER);
    int button = has(bits, KEY_VOLUMEUP) || has(bits, KEY_VOLUMEDOWN) || has(bits, KEY_POWER);
    unsigned long axes[ABS_CNT / (8 * sizeof(long)) + 1] = {0};
    unsigned long props[INPUT_PROP_CNT / (8 * sizeof(long)) + 1] = {0};
    ioctl(fd, EVIOCGBIT(EV_ABS, sizeof axes), axes);
    ioctl(fd, EVIOCGPROP(sizeof props), props);
    int touch = has(axes, ABS_MT_POSITION_X) && !has(props, INPUT_PROP_POINTER);
    if (!button && !touch && !(keyboard && want_keyboard)) { close(fd); continue; }
    /* Android must not react to these too. A compositor owns the keyboard. */
    /* a touchscreen is only ours while the onscreen keyboard is showing */
    if (touch ? !seat_active() : !(seat_active() && keyboard)) ioctl(fd, EVIOCGRAB, 1);
    memset(&dev[ndev], 0, sizeof dev[ndev]);
    if (touch) {
      struct input_absinfo x = {0}, y = {0}, slot = {0};
      ioctl(fd, EVIOCGABS(ABS_MT_POSITION_X), &x);
      ioctl(fd, EVIOCGABS(ABS_MT_POSITION_Y), &y);
      dev[ndev].touch = 1;
      dev[ndev].xmin = x.minimum; dev[ndev].xmax = x.maximum;
      dev[ndev].ymin = y.minimum; dev[ndev].ymax = y.maximum;
      dev[ndev].slots = has(axes, ABS_MT_SLOT) && !ioctl(fd, EVIOCGABS(ABS_MT_SLOT), &slot);
      dev[ndev].slot = slot.value;
    }
    dev[ndev].fd = fd; dev[ndev].num = n; dev[ndev].keyboard = keyboard && want_keyboard;
    char name[64] = "?";
    ioctl(fd, EVIOCGNAME(sizeof name), name);
    fprintf(stderr, "input: %s (%s)\n", name, dev[ndev].keyboard ? "keyboard" : touch ? "touch" : "buttons");
    ndev++;
  }
}

/* ---- onscreen keyboard: typing ---- */

static int repeat_key; /* index + 1 of a held key that repeats */
static long repeat_at;

static void resize_terminal(void) {
  int nc = (k.w - 2 * SIDE) / CW;
  int nr = (k.h - TOP - BOTTOM - (osk_on ? OSK_ROWS * OSK_KEY_H : 0)) / CH;
  if (nc < 1) nc = 1;
  if (nr < 1) nr = 1;
  if (nc == cols && nr == rows) { dirty = 1; return; }
  cols = nc; rows = nr;
  vterm_set_size(vt, rows, cols);
  vterm_screen_flush_damage(screen);
  vterm_state_get_cursorpos(vterm_obtain_state(vt), &cursor);
  struct winsize size = {.ws_row = rows, .ws_col = cols};
  ioctl(master, TIOCSWINSZ, &size);
  dirty = 1;
}

static void update_pinch(int i) {
  int first = -1, second = -1;
  for (int n = 0; n < FINGERS; n++) {
    if (!dev[i].finger[n].down) continue;
    if (first < 0) first = n;
    else { second = n; break; }
  }
  if (first < 0 || second < 0 || osk_on || menu_open || seat_active()) {
    pinch_active = 0;
    return;
  }
  int dx = abs(dev[i].finger[first].x - dev[i].finger[second].x);
  int dy = abs(dev[i].finger[first].y - dev[i].finger[second].y);
  int distance = dx + dy;
  if (!pinch_active || pinch_base_distance <= 0) {
    pinch_base_distance = distance;
    pinch_start_scale = font_scale;
    pinch_active = 1;
    return;
  }
  if (distance <= 0) return;
  float next = pinch_start_scale * (float)distance / pinch_base_distance;
  if (next < 0.75f) next = 0.75f;
  if (next > 3.0f) next = 3.0f;
  if (next < font_scale - 0.025f || next > font_scale + 0.025f) {
    font_scale = next;
    resize_terminal();
  }
}

static void type_key(const char *l) {
  VTermModifier mod = (shift ? VTERM_MOD_SHIFT : 0) | (ctrl ? VTERM_MOD_CTRL : 0) |
                      (alt ? VTERM_MOD_ALT : 0);
  if (!strcmp(l, "Shift")) { shift = (shift + 1) % 3; return; }
  if (!strcmp(l, "Ctrl")) { ctrl = !ctrl; return; }
  if (!strcmp(l, "Alt")) { alt = !alt; return; }
  if (!strcmp(l, "?123") || !strcmp(l, "abc")) { layer = !layer; build_keys(); return; }
  if (!strcmp(l, "Up")) vterm_keyboard_key(vt, VTERM_KEY_UP, mod);
  else if (!strcmp(l, "Down")) vterm_keyboard_key(vt, VTERM_KEY_DOWN, mod);
  else if (!strcmp(l, "Left")) vterm_keyboard_key(vt, VTERM_KEY_LEFT, mod);
  else if (!strcmp(l, "Right")) vterm_keyboard_key(vt, VTERM_KEY_RIGHT, mod);
  else {
    char c = !strcmp(l, "Esc") ? 27 : !strcmp(l, "Tab") ? '\t' : !strcmp(l, "Enter") ? '\r' :
             !strcmp(l, "Bksp") ? 127 : !strcmp(l, "Space") ? ' ' : l[0];
    if (shift && c >= 'a' && c <= 'z') c -= 32;
    if (ctrl) c &= 0x1f;
    if (alt) send_pty("\033", 1);
    send_pty(&c, 1);
  }
  if (shift == 1) shift = 0;
  ctrl = alt = 0;
}

static void release_keys(void) {
  repeat_key = 0;
  for (int i = 0; i < nkeys; i++) keys[i].held = 0;
  for (int i = 0; i < ndev; i++)
    for (int f = 0; f < FINGERS; f++)
      dev[i].finger[f].key = dev[i].finger[f].fresh = dev[i].finger[f].down = 0;
  pinch_active = 0;
  dirty = 1;
}

static void lift(struct finger *f) {
  if (f->key && f->key <= nkeys) {
    keys[f->key - 1].held = 0;
    if (repeat_key == f->key) repeat_key = 0;
    dirty = 1;
  }
  f->key = f->fresh = 0;
}

static void press(struct finger *f, int x, int y) {
  for (int i = 0; i < nkeys; i++) {
    if (x < keys[i].x || x >= keys[i].x + keys[i].w || y < keys[i].y || y >= keys[i].y + OSK_KEY_H)
      continue;
    char l[sizeof keys[i].label];
    strcpy(l, keys[i].label);
    keys[i].held = 1;
    f->key = i + 1;
    if (!strcmp(l, "Bksp") || !strcmp(l, "Up") || !strcmp(l, "Down") || !strcmp(l, "Left") ||
        !strcmp(l, "Right")) {
      repeat_key = i + 1;
      repeat_at = now_ms() + 400;
    }
    type_key(l);
    dirty = 1;
    return;
  }
}

static void touch_input(int i, const struct input_event *e) {
  int s = dev[i].slots ? dev[i].slot : 0;
  if (e->type == EV_ABS && e->code == ABS_MT_SLOT) { dev[i].slot = e->value; return; }
  if (s < 0 || s >= FINGERS) return;
  struct finger *f = &dev[i].finger[s];
  if (e->type == EV_ABS && e->code == ABS_MT_POSITION_X) f->x = e->value;
  else if (e->type == EV_ABS && e->code == ABS_MT_POSITION_Y) f->y = e->value;
  else if ((dev[i].slots && e->type == EV_ABS && e->code == ABS_MT_TRACKING_ID) ||
           (!dev[i].slots && e->type == EV_KEY && e->code == BTN_TOUCH)) {
    lift(f);
    f->down = dev[i].slots ? e->value >= 0 : e->value;
    f->fresh = f->down;
  } else if (e->type == EV_SYN && e->code == SYN_REPORT) {
    for (int n = 0; n < FINGERS; n++) { /* the position is complete now */
      struct finger *g = &dev[i].finger[n];
      if (!g->fresh) continue;
      g->fresh = 0;
      if (osk_on && !menu_open && dev[i].xmax > dev[i].xmin && dev[i].ymax > dev[i].ymin)
        press(g, (long)(g->x - dev[i].xmin) * k.w / (dev[i].xmax - dev[i].xmin + 1),
              (long)(g->y - dev[i].ymin) * k.h / (dev[i].ymax - dev[i].ymin + 1));
    }
    update_pinch(i);
  }
}

static void grab_touch(int on) {
  for (int i = 0; i < ndev; i++)
    if (dev[i].touch) ioctl(dev[i].fd, EVIOCGRAB, on);
  release_keys();
}

/* the terminal shrinks to make room for the keys */
static void set_osk(int on) {
  osk_on = on;
  shift = ctrl = alt = layer = 0;
  if (on) build_keys();
  if (!seat_active()) grab_touch(1);
  resize_terminal();
  memset(k.px, 0, (size_t)k.stride * k.h * 4);
  for (int i = 0; i < ITEMS; i++)
    if (menu[i].action == OSK)
      menu[i].label = on ? "Disable onscreen keyboard" : "Enable onscreen keyboard";
  dirty = 1;
}

/* ---- lending the screen to a compositor ---- */

static void grab_keyboards(int on) {
  for (int i = 0; i < ndev; i++)
    if (dev[i].keyboard) ioctl(dev[i].fd, EVIOCGRAB, on);
}
static void seat_acquire(void) {
  fprintf(stderr, "seat: a program asked for the screen\n");
  menu_open = 0;
  grab_keyboards(0);
  grab_touch(0);
  kms_pause();
}
static void seat_release(void) {
  fprintf(stderr, "seat: screen returned\n");
  if (kms_resume(&k)) quit = 1; /* cannot draw: end, so Android comes back */
  grab_keyboards(1);
  grab_touch(1);
  menu_open = 0;
  dirty = 1;
}
/* only display and input devices */
static int seat_open(const char *path) {
  char real[PATH_MAX];
  if (!realpath(path, real)) return -1;
  if (strncmp(real, "/dev/dri/", 9) && strncmp(real, "/dev/input/event", 16)) {
    errno = EPERM;
    return -1;
  }
  int fd = open(real, O_RDWR | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
  if (fd >= 0 && !strncmp(real, "/dev/dri/card", 13) && ioctl(fd, DRM_IOCTL_SET_MASTER, 0))
    perror("seat: SET_MASTER");
  return fd;
}
/* the client holds a copy of fd, so revoke through ours */
static void seat_suspend(int fd) {
  ioctl(fd, DRM_IOCTL_DROP_MASTER, 0); /* fails harmlessly on non-cards */
  ioctl(fd, 0x40044591 /* EVIOCREVOKE */, 0);
}
static void seat_restore(int fd) { ioctl(fd, DRM_IOCTL_SET_MASTER, 0); /* cards only */ }
static void seat_shut(int fd) {
  seat_suspend(fd);
  close(fd);
}
static const struct seat_ops seat_ops = {seat_acquire, seat_open,    seat_shut,
                                         seat_release, seat_suspend, seat_restore};

/* US layout: plain and shifted characters by key code */
static const char plain[] =
  "\0\0331234567890-=\177\tqwertyuiop[]\r\0asdfghjkl;'`\0\\zxcvbnm,./\0*\0 ";
static const char shifted[] =
  "\0\033!@#$%^&*()_+\177\tQWERTYUIOP{}\r\0ASDFGHJKL:\"~\0|ZXCVBNM<>?\0*\0 ";

static int lshift, rshift, lctrl, rctrl, lalt, ralt, caps;

static void key(int code, int value) {
  switch (code) {
    case KEY_LEFTSHIFT: lshift = value != 0; return;
    case KEY_RIGHTSHIFT: rshift = value != 0; return;
    case KEY_LEFTCTRL: lctrl = value != 0; return;
    case KEY_RIGHTCTRL: rctrl = value != 0; return;
    case KEY_LEFTALT: lalt = value != 0; return;
    case KEY_RIGHTALT: ralt = value != 0; return;
    case KEY_CAPSLOCK: if (value == 1) caps = !caps; return;
  }
  if (!value) return;
  VTermModifier mod = (lshift || rshift ? VTERM_MOD_SHIFT : 0) |
                      (lctrl || rctrl ? VTERM_MOD_CTRL : 0) | (lalt || ralt ? VTERM_MOD_ALT : 0);
  VTermKey special = VTERM_KEY_NONE;
  switch (code) {
    case KEY_UP: special = VTERM_KEY_UP; break;
    case KEY_DOWN: special = VTERM_KEY_DOWN; break;
    case KEY_LEFT: special = VTERM_KEY_LEFT; break;
    case KEY_RIGHT: special = VTERM_KEY_RIGHT; break;
    case KEY_HOME: special = VTERM_KEY_HOME; break;
    case KEY_END: special = VTERM_KEY_END; break;
    case KEY_PAGEUP: special = VTERM_KEY_PAGEUP; break;
    case KEY_PAGEDOWN: special = VTERM_KEY_PAGEDOWN; break;
    case KEY_INSERT: special = VTERM_KEY_INS; break;
    case KEY_DELETE: special = VTERM_KEY_DEL; break;
    case KEY_KPENTER: special = VTERM_KEY_ENTER; break;
  }
  if (code >= KEY_F1 && code <= KEY_F10) special = VTERM_KEY_FUNCTION(code - KEY_F1 + 1);
  if (special != VTERM_KEY_NONE) { vterm_keyboard_key(vt, special, mod); return; }
  if (code >= (int)sizeof plain - 1 || !plain[code]) return;
  char c = (mod & VTERM_MOD_SHIFT) ? shifted[code] : plain[code];
  if (caps && plain[code] >= 'a' && plain[code] <= 'z')
    c = (mod & VTERM_MOD_SHIFT) ? plain[code] : shifted[code];
  if (mod & VTERM_MOD_CTRL) c &= 0x1f;
  if (mod & VTERM_MOD_ALT) send_pty("\033", 1);
  send_pty(&c, 1);
}

/* If a compositor has the screen, pause it for as long as the menu is up. */
static void show_menu(void) {
  if (seat_active()) {
    seat_pause();
    if (!seat_active()) return; /* it hung up: the screen is already back */
    grab_keyboards(1);
    if (kms_resume(&k)) quit = 1;
  }
  release_keys();
  menu_open = 1;
  menu_at = confirm = 0;
  dirty = 1;
}
static void hide_menu(void) {
  menu_open = 0;
  dirty = 1;
  if (!seat_active()) return;
  grab_keyboards(0);
  kms_pause();
  seat_resume();
}

/* run directly, so a busy or broken shell cannot block it */
static void reboot_phone(const char *flag) {
  sync();
  if (!fork()) {
    execl("/system/bin/reboot", "reboot", flag, (char *)NULL);
    _exit(127);
  }
}

static int save_screenshot(char *path, size_t path_size) {
  const char *dir = "/data/adb/still-linux/sl-logs/screenshots";
  time_t t = time(NULL);
  struct tm tm;
  if (!localtime_r(&t, &tm) ||
      !strftime(path, path_size, "/data/adb/still-linux/sl-logs/screenshots/%Y%m%d-%H%M%S-screenshot.bmp", &tm))
    return -1;
  mkdir("/data/adb/still-linux/sl-logs", 0700);
  mkdir(dir, 0700);
  FILE *f = fopen(path, "wb");
  if (!f) return -1;
  unsigned row = (k.w * 3 + 3) & ~3u;
  unsigned size = 54 + row * k.h;
  unsigned char h[54] = {'B','M'};
  h[2] = size; h[3] = size >> 8; h[4] = size >> 16; h[5] = size >> 24;
  h[10] = 54; h[14] = 40;
  h[18] = k.w; h[19] = k.w >> 8; h[20] = k.w >> 16; h[21] = k.w >> 24;
  h[22] = k.h; h[23] = k.h >> 8; h[24] = k.h >> 16; h[25] = k.h >> 24;
  h[26] = 1; h[28] = 24;
  h[34] = (row * k.h); h[35] = (row * k.h) >> 8;
  h[36] = (row * k.h) >> 16; h[37] = (row * k.h) >> 24;
  if (fwrite(h, 1, sizeof h, f) != sizeof h) { fclose(f); unlink(path); return -1; }
  unsigned char pad[3] = {0};
  unsigned padding = row - k.w * 3;
  for (int y = k.h - 1; y >= 0; y--) {
    for (int x = 0; x < k.w; x++) {
      uint32_t px = k.px[(size_t)y * k.stride + x];
      unsigned char bgr[3] = {px, px >> 8, px >> 16};
      if (fwrite(bgr, 1, 3, f) != 3) { fclose(f); unlink(path); return -1; }
    }
    if (padding && fwrite(pad, 1, padding, f) != padding) { fclose(f); unlink(path); return -1; }
  }
  if (fclose(f)) { unlink(path); return -1; }
  return 0;
}

static void run_debug_action(const char *action, const char *arg, const char *success) {
  pid_t pid = fork();
  if (!pid) {
    if (arg)
      execl("/system/bin/sh", "sh", "/data/adb/modules/still-linux/features/cli/debug.sh",
            action, arg, (char *)NULL);
    else
      execl("/system/bin/sh", "sh", "/data/adb/modules/still-linux/features/cli/debug.sh",
            action, (char *)NULL);
    _exit(127);
  }
  int status = -1;
  if (pid > 0) waitpid(pid, &status, 0);
  if (pid > 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0) {
    snprintf(notice, sizeof notice, "%s", success);
  } else {
    snprintf(notice, sizeof notice, "Debug action failed; check sl-logs/latest-log.txt");
  }
  dirty = 1;
  redraw();
}

static void select_item(void) {
  int action = menu[menu_at].action;
  if (action >= EXIT && !confirm) { confirm = 1; return; }
  switch (action) {
    case CLOSE: hide_menu(); break;
    case TYPE: send_str(menu[menu_at].input); hide_menu(); break;
    case KILL: seat_evict(); break;
    case OSK: hide_menu(); set_osk(!osk_on); break;
    case SCREENSHOT: {
      char path[128];
      hide_menu();
      redraw(); /* flush the menu-free TTY frame before saving it */
      if (save_screenshot(path, sizeof path)) {
        snprintf(notice, sizeof notice, "Screenshot failed; check sl-logs/latest-log.txt");
        dirty = 1;
        redraw();
      } else {
        run_debug_action("record-screenshot", path,
                         "Screenshot saved internally; copied to sl-logs when storage returns");
      }
      break;
    }
    case COPYLOGS:
      hide_menu();
      run_debug_action("copy-shell-logs", NULL,
                       "Bash and SL logs saved internally; shared copy waits for storage");
      break;
    case EXIT: quit = 1; break;
    case REBOOT: reboot_phone(NULL); hide_menu(); break;
    case POWEROFF: reboot_phone("-p"); hide_menu(); break;
  }
}

static void move_menu(int step) {
  do menu_at = (menu_at + step + ITEMS) % ITEMS;
  while (!shown(menu_at));
  confirm = 0;
}

static int volup, voldown;
static long both_since;

/* returns 1 if the key was one of the phone's buttons */
static int button(int code, int value) {
  if (code != KEY_VOLUMEUP && code != KEY_VOLUMEDOWN && code != KEY_POWER) return 0;
  if (code == KEY_VOLUMEUP) volup = value != 0;
  if (code == KEY_VOLUMEDOWN) voldown = value != 0;
  if (volup && voldown) { if (!both_since) both_since = now_ms(); }
  else both_since = 0;
  if (value != 1) return 1;
  dirty = 1;
  if (!menu_open) { if (code == KEY_POWER) show_menu(); return 1; }
  if (code == KEY_VOLUMEUP) move_menu(-1);
  if (code == KEY_VOLUMEDOWN) move_menu(1);
  if (code == KEY_POWER) select_item();
  return 1;
}

static void read_input(int i) {
  struct input_event ev[32];
  ssize_t n = read(dev[i].fd, ev, sizeof ev);
  if (n < 0 && errno == ENODEV) { /* unplugged */
    close(dev[i].fd);
    dev[i] = dev[--ndev];
    lshift = rshift = lctrl = rctrl = lalt = ralt = 0;
    return;
  }
  for (int j = 0; j < n / (ssize_t)sizeof *ev; j++) {
    if (dev[i].touch && !seat_active()) touch_input(i, &ev[j]);
    else if (dev[i].touch && ev[j].type == EV_ABS && ev[j].code == ABS_MT_SLOT)
      dev[i].slot = ev[j].value; /* stay in step while not typing */
    if (ev[j].type == EV_KEY && !button(ev[j].code, ev[j].value) && dev[i].keyboard &&
        !seat_active())
      key(ev[j].code, ev[j].value);
  }
}

/* copy output to the SSH terminal, giving up if it stops reading */
static void mirror(const char *s, size_t n) {
  while (n) {
    struct pollfd p = {1, POLLOUT, 0};
    if (poll(&p, 1, 500) <= 0 || !(p.revents & POLLOUT)) return;
    ssize_t w = write(1, s, n > 512 ? 512 : n);
    if (w <= 0) return;
    s += w; n -= w;
  }
}

static pid_t start_shell(void) {
  master = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
  if (master < 0 || grantpt(master) || unlockpt(master)) { perror("pty"); return -1; }
  const char *name = ptsname(master), *sh = getenv("SL_SHELL");
  if (!sh) {
    if (access("/data/adb/still-linux/root/bin/bash", X_OK) == 0) sh = "/data/adb/still-linux/root/bin/bash";
    else sh = "/system/bin/sh";
  }
  struct winsize size = {.ws_row = rows, .ws_col = cols};
  pid_t pid = fork();
  if (pid) return pid;
  setsid();
  int fd = open(name, O_RDWR);
  if (fd < 0) _exit(127);
  ioctl(fd, TIOCSCTTY, 0);
  ioctl(fd, TIOCSWINSZ, &size);
  dup2(fd, 0); dup2(fd, 1); dup2(fd, 2);
  if (fd > 2) close(fd);
  signal(SIGHUP, SIG_DFL); signal(SIGPIPE, SIG_DFL);
  setenv("TERM", "xterm-256color", 1);
  setenv("HOME", "/data/adb/still-linux/root", 0);
  setenv("SEATD_SOCK", SEAT_SOCK, 1);
  setenv("LIBSEAT_BACKEND", "seatd", 1);
  if (chdir(getenv("HOME"))) {}
  const char *boxd = "/data/adb/modules/still-linux/features/boxd/bin/boxd";
  const char *module_services = "/data/adb/modules/still-linux/services";
  const char *internal_services = "/data/adb/still-linux/services";
  const char *sd_services = "/sdcard/SL/services";
  if (access(boxd, X_OK) == 0) {
    execl(boxd, boxd, "--userland-tty", "--tty-shell", sh,
          "--services-dir", module_services,
          "--services-dir", internal_services,
          "--services-dir", sd_services,
          "--journal-dir", "/data/adb/still-linux/sl-logs/boxd", (char *)NULL);
    dprintf(STDERR_FILENO, "BoxD failed to start: %s\n", strerror(errno));
  } else {
    dprintf(STDERR_FILENO, "BoxD unavailable at %s; services will not start\n", boxd);
  }
  execl(sh, sh, "-i", (char *)NULL);
  _exit(127);
}

int tty_main(int argc, char **argv) {
  const char *mode = argc > 1 ? argv[1] : "";
  int use_ssh = !strcmp(mode, "ssh") || !strcmp(mode, "both");
  int use_keys = !strcmp(mode, "keys") || !strcmp(mode, "both");
  int buttons_only = !strcmp(mode, "buttons");
  if (!(use_ssh || use_keys || buttons_only) || argc < 3) {
    fputs("usage: sl-drm-bin tty keys|ssh|both|buttons SECONDS [PID]\n", stderr);
    return 2;
  }
  long seconds = atol(argv[2]);
  int composer = argc > 3 ? atoi(argv[3]) : 0;

  signal(SIGHUP, SIG_IGN); signal(SIGPIPE, SIG_IGN);
  signal(SIGINT, on_signal); signal(SIGTERM, on_signal);
  /* stdout carries the terminal in ssh modes: report on stderr instead */
  int term_out = dup(1);
  dup2(2, 1);
  if (kms_open(&k, composer)) return 1;
  cols = (k.w - 2 * SIDE) / CW;
  rows = (k.h - TOP - BOTTOM) / CH;
  fprintf(stderr, "terminal is %d columns by %d rows\n", cols, rows);

  vt = vterm_new(rows, cols);
  vterm_set_utf8(vt, 1);
  vterm_output_set_callback(vt, reply, NULL);
  screen = vterm_obtain_screen(vt);
  vterm_screen_set_callbacks(screen, &callbacks, NULL);
  vterm_screen_enable_altscreen(screen, 1);
  vterm_screen_reset(screen, 1);

  pid_t shell = start_shell();
  struct termios saved;
  int raw = 0;
  dup2(term_out, 1);
  if (use_ssh && !tcgetattr(0, &saved)) {
    struct termios t = saved;
    cfmakeraw(&t);
    raw = !tcsetattr(0, TCSANOW, &t);
  }

  /* a stolen screen is Android's own handle: never lend that out */
  if (!composer) {
    mkdir(SEAT_DIR, 0755);
    if (seat_listen(SEAT_SOCK, &seat_ops)) perror("seat: cannot listen");
  }

  long end = seconds > 0 ? now_ms() + seconds * 1000 : 0, scanned = -5000, status_scanned = -5000, drawn = 0;
  int ssh_alive = use_ssh;
  while (shell > 0 && !quit) {
    long now = now_ms();
    if (end && now >= end) break;
    if (both_since && now - both_since >= 2000) {
      if (!seat_active()) break;
      seat_evict(); /* first hold: back to the tty. Hold again to quit. */
      both_since = 0;
    }
    /* if Android restarted the composer, give the screen back to it */
    if (composer && kill(composer, 0)) break;
    if (repeat_key && now >= repeat_at) {
      type_key(keys[repeat_key - 1].label);
      repeat_at = now + 80;
      dirty = 1;
    }
    if (now - scanned >= 2000) { scan_input(use_keys); scanned = now; }
    if (now - status_scanned >= 1000) { update_status(now); status_scanned = now; }
    if (dirty && (!seat_active() || menu_open) && now - drawn >= 30) { dirty = 0; redraw(); drawn = now; }

    struct pollfd p[4 + MAXDEV];
    p[0] = (struct pollfd){master, POLLIN, 0};
    p[1] = (struct pollfd){ssh_alive ? 0 : -1, POLLIN, 0};
    for (int i = 0; i < ndev; i++) p[2 + i] = (struct pollfd){dev[i].fd, POLLIN, 0};
    int count = ndev, seat[2];
    seat_pollfds(seat);
    for (int i = 0; i < 2; i++) p[2 + count + i] = (struct pollfd){seat[i], POLLIN, 0};
    if (poll(p, 4 + count, dirty && (!seat_active() || menu_open) ? 30 : repeat_key ? 40 : 200) < 0) continue;
    char buf[4096];
    if (p[0].revents) {
      ssize_t n = read(master, buf, sizeof buf);
      if (n <= 0) break; /* the shell exited */
      mute = use_ssh && ssh_alive; /* answering too would double the reply */
      vterm_input_write(vt, buf, n);
      mute = 0;
      vterm_screen_flush_damage(screen);
      if (use_ssh && ssh_alive) mirror(buf, n);
      dirty = 1;
    }
    if (p[1].revents) {
      ssize_t n = read(0, buf, sizeof buf);
      if (n > 0) send_pty(buf, n);
      else {
        ssh_alive = 0;
        if (!use_keys) break; /* nothing left to type with */
      }
    }
    for (int i = count - 1; i >= 0; i--)
      if (p[2 + i].revents) read_input(i);
    if (p[2 + count].revents || p[3 + count].revents) seat_handle();
  }

  seat_close(); /* before Android needs the screen back */
  if (ping_pid > 0) { kill(ping_pid, SIGTERM); waitpid(ping_pid, NULL, 0); ping_pid = -1; }
  if (raw) tcsetattr(0, TCSANOW, &saved);
  for (int i = 0; i < ndev; i++) close(dev[i].fd);
  if (shell > 0) { kill(-shell, SIGHUP); close(master); waitpid(shell, NULL, WNOHANG); }
  dup2(2, 1);
  kms_close(&k);
  return shell > 0 ? 0 : 1;
}

/* ---- sl-drm-bin touch SECONDS [PID]: colour the screen by finger count ---- */

#define SLOTS 64
struct touch {
  int fd, slots, slot;      /* slots 0: the old protocol without slots */
  int down[SLOTS];
  int count, seen, pending; /* old protocol only */
};

static int fingers(const struct touch *t) {
  if (!t->slots) return t->count;
  int n = 0;
  for (int i = 0; i < SLOTS; i++) n += t->down[i];
  return n;
}

static void touch_event(struct touch *t, const struct input_event *e) {
  if (e->type == EV_ABS && e->code == ABS_MT_SLOT) t->slot = e->value;
  else if (e->type == EV_ABS && e->code == ABS_MT_TRACKING_ID) {
    if (t->slot >= 0 && t->slot < SLOTS) t->down[t->slot] = e->value >= 0;
  } else if (e->type == EV_ABS && e->code == ABS_MT_POSITION_X) t->seen = 1;
  else if (e->type == EV_SYN && e->code == SYN_MT_REPORT) { t->pending += t->seen; t->seen = 0; }
  else if (e->type == EV_SYN && e->code == SYN_REPORT) { t->count = t->pending; t->pending = 0; }
}

static void touch_draw(int n, int left, int found) {
  uint32_t bg = n > 1 ? 0xd00000 : n == 1 ? 0x0040e0 : 0x00a000;
  for (int y = 0; y < k.h; y++)
    for (int x = 0; x < k.w; x++) k.px[(size_t)y * k.stride + x] = bg;
  char text[80];
  int len = snprintf(text, sizeof text, "%sPower: exit | auto exit in %ds",
                     found ? "" : "NO TOUCHSCREEN | ", left);
  int col = len < cols ? (cols - len) / 2 : 0;
  for (int i = 0; i < len && col < cols; i++, col++)
    draw_char(col, rows, (unsigned char)text[i], 0xffffff, bg, 1);
  kms_flush(&k);
}

int touch_main(int argc, char **argv) {
  long seconds = argc > 1 ? atol(argv[1]) : 0;
  int composer = argc > 2 ? atoi(argv[2]) : 0;
  if (seconds < 1) return 2;
  signal(SIGHUP, SIG_IGN); signal(SIGPIPE, SIG_IGN);
  signal(SIGINT, on_signal); signal(SIGTERM, on_signal);
  if (kms_open(&k, composer)) return 1;
  cols = (k.w - 2 * SIDE) / CW;
  rows = (k.h - TOP - BOTTOM) / CH;

  struct touch t[MAXDEV] = {0};
  struct pollfd p[MAXDEV];
  int n = 0, found = 0;
  for (int num = 0; num < 64 && n < MAXDEV; num++) {
    char path[32];
    snprintf(path, sizeof path, "/dev/input/event%d", num);
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) continue;
    unsigned long keys[KEY_CNT / (8 * sizeof(long)) + 1] = {0};
    unsigned long axes[ABS_CNT / (8 * sizeof(long)) + 1] = {0};
    unsigned long props[INPUT_PROP_CNT / (8 * sizeof(long)) + 1] = {0};
    ioctl(fd, EVIOCGBIT(EV_KEY, sizeof keys), keys);
    ioctl(fd, EVIOCGBIT(EV_ABS, sizeof axes), axes);
    ioctl(fd, EVIOCGPROP(sizeof props), props);
    /* touchpads are "pointer" devices: not the screen */
    int touch = has(axes, ABS_MT_POSITION_X) && !has(props, INPUT_PROP_POINTER);
    if (!touch && !has(keys, KEY_POWER)) { close(fd); continue; }
    ioctl(fd, EVIOCGRAB, 1); /* Android must not react */
    char name[64] = "?";
    ioctl(fd, EVIOCGNAME(sizeof name), name);
    fprintf(stderr, "input: %s (%s)\n", name, touch ? "touch" : "power");
    struct input_absinfo slot;
    t[n].fd = fd;
    if (touch && has(axes, ABS_MT_SLOT) && !ioctl(fd, EVIOCGABS(ABS_MT_SLOT), &slot)) {
      t[n].slots = 1;
      t[n].slot = slot.value;
    }
    found |= touch;
    p[n] = (struct pollfd){fd, POLLIN, 0};
    n++;
  }

  long end = now_ms() + seconds * 1000;
  int last = -1, last_left = -1, most = 0;
  while (!quit && now_ms() < end) {
    int count = 0, left = (end - now_ms() + 999) / 1000;
    for (int i = 0; i < n; i++) count += fingers(&t[i]);
    if (count > most) most = count;
    if (count != last || left != last_left) touch_draw(count, left, found);
    last = count; last_left = left;
    if (poll(p, n, 100) <= 0) continue;
    for (int i = 0; i < n; i++) {
      if (!p[i].revents) continue;
      struct input_event ev[64];
      ssize_t got = read(p[i].fd, ev, sizeof ev);
      if (got < 0 && errno == ENODEV) { p[i].fd = -1; memset(&t[i], 0, sizeof t[i]); }
      for (int j = 0; j < got / (ssize_t)sizeof *ev; j++) {
        if (ev[j].type == EV_KEY && ev[j].code == KEY_POWER && ev[j].value == 1) quit = 1;
        touch_event(&t[i], &ev[j]);
      }
    }
  }
  fprintf(stderr, "most fingers seen: %d\n", most);
  for (int i = 0; i < n; i++)
    if (p[i].fd >= 0) close(p[i].fd);
  kms_close(&k);
  return 0;
}
