/* The screen, as seen by sl-drm-bin's commands. Implemented in drm.c. */
#include <stdint.h>

struct kms {
  uint32_t *px;   /* XRGB8888 */
  int w, h;
  int stride;     /* in pixels */
  int stolen_pid; /* composer we froze, or 0 */
};

int kms_open(struct kms *k, int pid); /* pid 0: take it, else steal it from pid */
void kms_flush(struct kms *k);
void kms_close(struct kms *k);
void kms_pause(void);              /* let another program drive the screen */
int kms_resume(struct kms *k);     /* take it back and show our buffer again */
int tty_main(int argc, char **argv);
int touch_main(int argc, char **argv);
