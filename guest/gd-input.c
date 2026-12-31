// guest/gd-input.c
// Δέχεται τα γεγονότα πληκτρολογίου και ποντικιού από το Mac (vsock 5001) και τα παίζει
// στο Linux με το uinput. Μόνο ο κεντρικός υπολογιστής (CID 2) γίνεται δεκτός.
//
// Πλαίσιο (Mac -> Linux):  u16 count, count x { u32 page, u32 usage, i32 value }  (little endian)
// Απάντηση (Linux -> Mac): u8 μάσκα λυχνιών (1 Num, 2 Caps, 4 Scroll)
// Ειδικό: page 0xFFFF, usage 1 = άφησε όλα τα πατημένα πλήκτρα.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/uinput.h>
#include <linux/vm_sockets.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

#define PORT 5001
#define MAX_EVENTS 512

static int dry;                       // --dry: γράφει τα γεγονότα στην έξοδο, για δοκιμές
static int kbd = -1, mouse = -1;
static unsigned char down[KEY_MAX + 1];

// USB HID Usage Page 0x07 -> κωδικοί Linux (ίδιος πίνακας με του πυρήνα, χωρίς το πλήκτρο Power)
static const unsigned char KEYS[256] = {
      0,  0,  0,  0, 30, 48, 46, 32, 18, 33, 34, 35, 23, 36, 37, 38,
     50, 49, 24, 25, 16, 19, 31, 20, 22, 47, 17, 45, 21, 44,  2,  3,
      4,  5,  6,  7,  8,  9, 10, 11, 28,  1, 14, 15, 57, 12, 13, 26,
     27, 43, 43, 39, 40, 41, 51, 52, 53, 58, 59, 60, 61, 62, 63, 64,
     65, 66, 67, 68, 87, 88, 99, 70,119,110,102,104,111,107,109,106,
    105,108,103, 69, 98, 55, 74, 78, 96, 79, 80, 81, 75, 76, 77, 71,
     72, 73, 82, 83, 86,127,  0,117,183,184,185,186,187,188,189,190,
    191,192,193,194,134,138,130,132,128,129,131,137,133,135,136,113,
    115,114,  0,  0,  0,121,  0, 89, 93,124, 92, 94, 95,  0,  0,  0,
    122,123, 90, 91, 85,  0,  0,  0,  0,  0,  0,  0,111,  0,  0,  0,
      0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,
      0,  0,  0,  0,  0,  0,179,180,  0,  0,  0,  0,  0,  0,  0,  0,
      0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,
      0,  0,  0,  0,  0,  0,  0,  0,111,  0,  0,  0,  0,  0,  0,  0,
     29, 42, 56,125, 97, 54,100,126,  0,  0,  0,  0,  0,  0,  0,  0,
};

static const struct { uint16_t usage, code; } MEDIA[] = {
    {0x0E2, KEY_MUTE}, {0x0E9, KEY_VOLUMEUP}, {0x0EA, KEY_VOLUMEDOWN}, {0x0CD, KEY_PLAYPAUSE},
    {0x0B5, KEY_NEXTSONG}, {0x0B6, KEY_PREVIOUSSONG}, {0x0B7, KEY_STOPCD}, {0x192, KEY_CALC},
    {0x18A, KEY_MAIL}, {0x223, KEY_HOMEPAGE}, {0x221, KEY_SEARCH}, {0x224, KEY_BACK}, {0x225, KEY_FORWARD},
};
#define N_MEDIA (sizeof MEDIA / sizeof MEDIA[0])

static void die(const char *what) { fprintf(stderr, "gd-input: %s: %s\n", what, strerror(errno)); exit(1); }

static void put(int fd, int type, int code, int value) {
    if (dry) { printf("%s %d %d %d\n", fd == 1 ? "K" : "M", type, code, value); return; }
    struct input_event e = {0};
    e.type = type; e.code = code; e.value = value;
    if (write(fd, &e, sizeof e) != sizeof e) fprintf(stderr, "gd-input: uinput: %s\n", strerror(errno));
}

static int make(const char *name, int product, int is_mouse) {
    if (dry) return is_mouse ? 2 : 1;
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) die("/dev/uinput");
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    if (is_mouse) {
        ioctl(fd, UI_SET_EVBIT, EV_REL);
        for (int b = BTN_LEFT; b <= BTN_TASK; b++) ioctl(fd, UI_SET_KEYBIT, b);
        int rel[] = {REL_X, REL_Y, REL_WHEEL, REL_HWHEEL, REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES};
        for (unsigned i = 0; i < sizeof rel / sizeof *rel; i++) ioctl(fd, UI_SET_RELBIT, rel[i]);
    } else {
        ioctl(fd, UI_SET_EVBIT, EV_REP);
        ioctl(fd, UI_SET_EVBIT, EV_LED);
        for (int l = LED_NUML; l <= LED_SCROLLL; l++) ioctl(fd, UI_SET_LEDBIT, l);
        for (int i = 0; i < 256; i++) if (KEYS[i]) ioctl(fd, UI_SET_KEYBIT, KEYS[i]);
        for (unsigned i = 0; i < N_MEDIA; i++) ioctl(fd, UI_SET_KEYBIT, MEDIA[i].code);
    }
    struct uinput_setup s = {0};
    s.id.bustype = BUS_VIRTUAL; s.id.vendor = 0x4744; s.id.product = product; s.id.version = 1;
    snprintf(s.name, sizeof s.name, "%s", name);
    if (ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) die("uinput create");
    return fd;
}

static int touched_k, touched_m;

static void key(int fd, int code, int value) {
    if (!code || code > KEY_MAX) return;
    value = value != 0;
    if (down[code] == value) return;      // δύο πληκτρολόγια στην ίδια θέση δεν μπερδεύονται
    down[code] = value;
    put(fd, EV_KEY, code, value);
    if (fd == mouse) touched_m = 1; else touched_k = 1;
}

static void release_all(void) {
    for (int c = 0; c <= KEY_MAX; c++)
        if (down[c]) key(c >= BTN_MISC && c <= BTN_TASK ? mouse : kbd, c, 0);
}

static void sync_all(void) {
    if (touched_k) put(kbd, EV_SYN, SYN_REPORT, 0);
    if (touched_m) put(mouse, EV_SYN, SYN_REPORT, 0);
    touched_k = touched_m = 0;
}

static void event(uint32_t page, uint32_t usage, int32_t v) {
    if (page == 0x07) { if (usage >= 4 && usage < 256) key(kbd, KEYS[usage], v); }
    else if (page == 0x09) { if (usage >= 1 && usage <= 8) key(mouse, BTN_LEFT + (int)usage - 1, v); }
    else if (page == 0x01) {
        if (!v) return;
        if (usage == 0x30) put(mouse, EV_REL, REL_X, v);
        else if (usage == 0x31) put(mouse, EV_REL, REL_Y, v);
        else if (usage == 0x38) { put(mouse, EV_REL, REL_WHEEL_HI_RES, v * 120); put(mouse, EV_REL, REL_WHEEL, v); }
        else return;
        touched_m = 1;
    } else if (page == 0x0C) {
        if (usage == 0x238) {
            if (!v) return;
            put(mouse, EV_REL, REL_HWHEEL_HI_RES, v * 120); put(mouse, EV_REL, REL_HWHEEL, v); touched_m = 1;
            return;
        }
        for (unsigned i = 0; i < N_MEDIA; i++) if (MEDIA[i].usage == usage) key(kbd, MEDIA[i].code, v);
    } else if (page == 0xFFFF && usage == 1) release_all();
}

static uint32_t le32(const unsigned char *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }

static int full(int fd, unsigned char *b, size_t n) {
    while (n) {
        ssize_t r = read(fd, b, n);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) return 0;
        b += r; n -= (size_t)r;
    }
    return 1;
}

static int frame(int fd) {
    unsigned char h[2], b[MAX_EVENTS * 12];
    if (!full(fd, h, 2)) return 0;
    unsigned n = h[0] | h[1] << 8;
    if (n > MAX_EVENTS) { fprintf(stderr, "gd-input: άκυρο πλαίσιο %u\n", n); return 0; }
    if (!full(fd, b, n * 12)) return 0;
    for (unsigned i = 0; i < n; i++) event(le32(b + i * 12), le32(b + i * 12 + 4), (int32_t)le32(b + i * 12 + 8));
    sync_all();
    return 1;
}

static unsigned char leds;
static int read_leds(void) {              // 1 αν άλλαξαν
    struct input_event e; unsigned char was = leds;
    while (read(kbd, &e, sizeof e) == sizeof e)
        if (e.type == EV_LED && e.code <= LED_SCROLLL)
            leds = e.value ? leds | 1 << e.code : leds & ~(1 << e.code);
    return leds != was;
}

static void serve(int c) {
    if (write(c, &leds, 1) != 1) return;
    for (;;) {
        struct pollfd p[2] = {{c, POLLIN, 0}, {kbd, POLLIN, 0}};
        if (poll(p, 2, -1) < 0) { if (errno == EINTR) continue; return; }
        if (p[1].revents && read_leds() && write(c, &leds, 1) != 1) return;
        if (p[0].revents && !frame(c)) return;
    }
}

int main(int argc, char **argv) {
    dry = argc > 1 && !strcmp(argv[1], "--dry");
    kbd = make("GrandDesk Keyboard", 1, 0);
    mouse = make("GrandDesk Mouse", 2, 1);
    if (dry) { while (frame(0)) puts("--"); return 0; }

    int s = socket(AF_VSOCK, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (s < 0) die("vsock");
    struct sockaddr_vm a = {.svm_family = AF_VSOCK, .svm_cid = VMADDR_CID_ANY, .svm_port = PORT};
    if (bind(s, (void *)&a, sizeof a) < 0 || listen(s, 4) < 0) die("vsock bind");
    signal(SIGPIPE, SIG_IGN);
    fprintf(stderr, "gd-input: έτοιμο\n");
    for (;;) {
        struct sockaddr_vm p; socklen_t l = sizeof p;
        int c = accept4(s, (void *)&p, &l, SOCK_CLOEXEC);
        if (c < 0) continue;
        if (p.svm_cid != VMADDR_CID_HOST) { close(c); continue; }
        serve(c);
        release_all(); sync_all();
        close(c);
    }
}
