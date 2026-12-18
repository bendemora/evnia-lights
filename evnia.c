// evnia: control the Ambiglow LEDs on a Philips Evnia 49M2C8900 from macOS.
//
// Protocol (reverse-engineered by @tomasf, github.com/tomasf/evnia, MIT):
//   ENE KB7730 LED controller, USB 0CF2:B201, vendor control transfers on EP0.
//   Write: bmRequestType 0x40, bRequest 0x80, wValue 0, wIndex = register.
//   Read:  bmRequestType 0xC0, bRequest 0x81, wValue 0, wIndex = register.
//   0xE020 and 0xE030: 16-byte ownership block puts the LEDs under software control.
//   0xE100..0xE183:    44 LEDs x RGB frame buffer.
//   0xE020..0xE05F:    64-byte control region; restoring the original hands control back to the OSD.
//
// This file is an independent implementation of that documented protocol.

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef EVNIA_VERSION
#define EVNIA_VERSION "dev"
#endif

#define EVNIA_VID 0x0CF2
#define EVNIA_PID 0xB201
#define REG_CTRL_A 0xE020
#define REG_CTRL_B 0xE030
#define REG_FRAME 0xE100
#define CTRL_LEN 64
#define NLEDS 44

typedef IOUSBDeviceInterface245 **Dev;

static const uint8_t OWNERSHIP[16] = {0x01, 0x00, 0x02, 0x04, 0x00, 0x05, 0x00, 0x00,
                                      0x00, 0x02, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x01};

static Dev g_dev = NULL;
static int g_opened = 0;
static volatile sig_atomic_t g_stop = 0;

static void on_signal(int sig) { (void)sig; g_stop = 1; }

static void die(const char *msg) {
    fprintf(stderr, "evnia: %s\n", msg);
    exit(1);
}

// ---------- USB plumbing ----------

static Dev find_device(void) {
    CFMutableDictionaryRef match = IOServiceMatching(kIOUSBDeviceClassName);
    if (!match) return NULL;
    int vid = EVNIA_VID, pid = EVNIA_PID;
    CFNumberRef v = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &vid);
    CFNumberRef p = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &pid);
    CFDictionarySetValue(match, CFSTR(kUSBVendorID), v);
    CFDictionarySetValue(match, CFSTR(kUSBProductID), p);
    CFRelease(v);
    CFRelease(p);

    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, match);  // consumes match
    if (!svc) return NULL;

    IOCFPlugInInterface **plug = NULL;
    SInt32 score = 0;
    kern_return_t kr = IOCreatePlugInInterfaceForService(svc, kIOUSBDeviceUserClientTypeID,
                                                         kIOCFPlugInInterfaceID, &plug, &score);
    IOObjectRelease(svc);
    if (kr != KERN_SUCCESS || !plug) return NULL;

    Dev dev = NULL;
    (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID245), (LPVOID *)&dev);
    (*plug)->Release(plug);
    return dev;
}

static void connect_device(void) {
    g_dev = find_device();
    if (!g_dev)
        die("lighting controller (USB 0CF2:B201) not found. Connect the monitor's USB upstream "
            "port to this Mac and try again.");
    IOReturn r = (*g_dev)->USBDeviceOpen(g_dev);
    if (r == kIOReturnExclusiveAccess) r = (*g_dev)->USBDeviceOpenSeize(g_dev);
    // Control requests on EP0 often work without an exclusive open, so carry on either way.
    g_opened = (r == kIOReturnSuccess);
}

static void disconnect_device(void) {
    if (!g_dev) return;
    if (g_opened) (*g_dev)->USBDeviceClose(g_dev);
    (*g_dev)->Release(g_dev);
    g_dev = NULL;
}

static IOReturn xfer(int in, uint16_t reg, void *buf, uint16_t len) {
    IOUSBDevRequestTO req;
    memset(&req, 0, sizeof req);
    req.bmRequestType = in ? 0xC0 : 0x40;
    req.bRequest = in ? 0x81 : 0x80;
    req.wValue = 0;
    req.wIndex = reg;
    req.wLength = len;
    req.pData = buf;
    req.noDataTimeout = 1000;
    req.completionTimeout = 1000;
    return (*g_dev)->DeviceRequestTO(g_dev, &req);
}

// Write a block in one transfer; if the controller rejects that, fall back to 16-byte chunks.
static IOReturn write_block(uint16_t reg, const uint8_t *data, uint16_t len) {
    uint8_t tmp[512];
    memcpy(tmp, data, len);
    IOReturn r = xfer(0, reg, tmp, len);
    if (r == kIOReturnSuccess) return r;
    for (uint16_t off = 0; off < len; off += 16) {
        uint16_t n = (uint16_t)((len - off) < 16 ? (len - off) : 16);
        memcpy(tmp, data + off, n);
        r = xfer(0, (uint16_t)(reg + off), tmp, n);
        if (r != kIOReturnSuccess) return r;
    }
    return kIOReturnSuccess;
}

static IOReturn read_block(uint16_t reg, uint8_t *out, uint16_t len) {
    IOReturn r = xfer(1, reg, out, len);
    if (r == kIOReturnSuccess) return r;
    for (uint16_t off = 0; off < len; off += 16) {
        uint16_t n = (uint16_t)((len - off) < 16 ? (len - off) : 16);
        r = xfer(1, (uint16_t)(reg + off), out + off, n);
        if (r != kIOReturnSuccess) return r;
    }
    return kIOReturnSuccess;
}

// ---------- baseline (needed to hand control back to the monitor's OSD) ----------

static void baseline_path(char *out, size_t n) {
    const char *home = getenv("HOME");
    snprintf(out, n, "%s/.config/evnia/baseline.bin", home ? home : ".");
}

static int load_baseline(uint8_t *buf) {
    char path[1024];
    baseline_path(path, sizeof path);
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    size_t got = fread(buf, 1, CTRL_LEN, f);
    fclose(f);
    return got == CTRL_LEN;
}

// Capture the monitor's own control state before we take over, once.
// The ownership block starts with 0x01, the monitor's own state with 0x00, so a
// read taken while we already own the LEDs is never saved as the baseline.
static void ensure_baseline(void) {
    uint8_t buf[CTRL_LEN];
    if (load_baseline(buf)) return;
    if (read_block(REG_CTRL_A, buf, CTRL_LEN) != kIOReturnSuccess) {
        fprintf(stderr, "evnia: note: could not read the monitor's lighting state, so "
                        "'evnia release' will not work. Power-cycling the monitor hands "
                        "lighting back to its menu instead.\n");
        return;
    }
    if (buf[0] != 0x00) return;
    char path[1024], dir[1024];
    baseline_path(path, sizeof path);
    const char *home = getenv("HOME");
    snprintf(dir, sizeof dir, "%s/.config", home ? home : ".");
    mkdir(dir, 0755);
    snprintf(dir, sizeof dir, "%s/.config/evnia", home ? home : ".");
    mkdir(dir, 0755);
    FILE *f = fopen(path, "wb");
    if (!f) return;
    fwrite(buf, 1, CTRL_LEN, f);
    fclose(f);
}

// ---------- lighting ----------

static void take_control(void) {
    ensure_baseline();
    if (write_block(REG_CTRL_A, OWNERSHIP, 16) != kIOReturnSuccess ||
        write_block(REG_CTRL_B, OWNERSHIP, 16) != kIOReturnSuccess)
        die("the controller refused the take-control command.");
}

static IOReturn send_frame(const uint8_t rgb[NLEDS * 3]) {
    return write_block(REG_FRAME, rgb, NLEDS * 3);
}

static void fill(uint8_t rgb[NLEDS * 3], uint8_t r, uint8_t g, uint8_t b) {
    for (int i = 0; i < NLEDS; i++) {
        rgb[i * 3] = r;
        rgb[i * 3 + 1] = g;
        rgb[i * 3 + 2] = b;
    }
}

static void hsv(double h, double s, double v, uint8_t *r, uint8_t *g, uint8_t *b) {
    h = fmod(h, 360.0);
    if (h < 0) h += 360.0;
    double c = v * s, x = c * (1 - fabs(fmod(h / 60.0, 2) - 1)), m = v - c, rr, gg, bb;
    if (h < 60) { rr = c; gg = x; bb = 0; }
    else if (h < 120) { rr = x; gg = c; bb = 0; }
    else if (h < 180) { rr = 0; gg = c; bb = x; }
    else if (h < 240) { rr = 0; gg = x; bb = c; }
    else if (h < 300) { rr = x; gg = 0; bb = c; }
    else { rr = c; gg = 0; bb = x; }
    *r = (uint8_t)lround((rr + m) * 255);
    *g = (uint8_t)lround((gg + m) * 255);
    *b = (uint8_t)lround((bb + m) * 255);
}

// ---------- colour parsing ----------

static const struct { const char *name; uint32_t rgb; } NAMES[] = {
    {"white", 0xFFFFFF}, {"warm", 0xFF9A3C}, {"red", 0xFF0000},    {"orange", 0xFF5A00},
    {"yellow", 0xFFC800}, {"green", 0x00FF00}, {"cyan", 0x00FFFF}, {"blue", 0x0000FF},
    {"purple", 0x8000FF}, {"pink", 0xFF2080}, {"magenta", 0xFF00FF},
};

static int parse_colour(const char *s, uint8_t *r, uint8_t *g, uint8_t *b) {
    char low[32];
    size_t i;
    for (i = 0; s[i] && i < sizeof low - 1; i++) low[i] = (char)tolower((unsigned char)s[i]);
    low[i] = 0;
    for (size_t k = 0; k < sizeof NAMES / sizeof NAMES[0]; k++) {
        if (strcmp(low, NAMES[k].name) == 0) {
            *r = NAMES[k].rgb >> 16; *g = (NAMES[k].rgb >> 8) & 0xFF; *b = NAMES[k].rgb & 0xFF;
            return 1;
        }
    }
    const char *h = low[0] == '#' ? low + 1 : low;
    if (strlen(h) != 6) return 0;
    for (int k = 0; k < 6; k++) if (!isxdigit((unsigned char)h[k])) return 0;
    unsigned long v = strtoul(h, NULL, 16);
    *r = v >> 16; *g = (v >> 8) & 0xFF; *b = v & 0xFF;
    return 1;
}

static int parse_brightness(int argc, char **argv, int from) {
    for (int i = from; i < argc; i++) {
        if (strcmp(argv[i], "-b") == 0 || strcmp(argv[i], "--brightness") == 0) {
            if (i + 1 >= argc) die("--brightness needs a value from 0 to 100.");
            int v = atoi(argv[i + 1]);
            if (v < 0 || v > 100) die("brightness must be from 0 to 100.");
            return v;
        }
    }
    return 100;
}

static uint8_t scale(uint8_t c, int pct) { return (uint8_t)((c * pct + 50) / 100); }

// ---------- commands ----------

static void usage(void) {
    puts("evnia: control the Ambiglow lighting on a Philips Evnia 49M2C8900\n"
         "\n"
         "  evnia color <name|RRGGBB> [-b 0-100]   solid colour, optional brightness %\n"
         "  evnia off                              lights off (stays under Mac control)\n"
         "  evnia rainbow [-b 0-100]               rolling rainbow until Ctrl-C\n"
         "  evnia breathe <name|RRGGBB> [-b 0-100] slow pulse until Ctrl-C\n"
         "  evnia release                          hand lighting back to the monitor menu\n"
         "  evnia probe                            check the controller is reachable\n"
         "  evnia --version                        show the version\n"
         "\n"
         "Colour names: white warm red orange yellow green cyan blue purple pink magenta");
}

static int cmd_probe(void) {
    connect_device();
    printf("Controller found (USB 0CF2:B201). Exclusive open: %s\n", g_opened ? "yes" : "no");
    uint8_t buf[CTRL_LEN];
    IOReturn r = read_block(REG_CTRL_A, buf, CTRL_LEN);
    if (r != kIOReturnSuccess) {
        printf("Reading the control region failed (IOReturn 0x%08x).\n", r);
    } else {
        printf("Control region 0xE020..0xE05F:\n");
        for (int i = 0; i < CTRL_LEN; i++) printf("%02X%s", buf[i], (i % 16 == 15) ? "\n" : " ");
        printf("State: %s\n", buf[0] == 0x01 ? "under Mac control" : "under monitor control");
    }
    uint8_t base[CTRL_LEN];
    printf("Saved baseline for 'release': %s\n", load_baseline(base) ? "yes" : "not yet");
    disconnect_device();
    return 0;
}

static int cmd_color(int argc, char **argv) {
    uint8_t r, g, b;
    if (argc < 3 || !parse_colour(argv[2], &r, &g, &b)) {
        usage();
        return 2;
    }
    int pct = parse_brightness(argc, argv, 3);
    uint8_t frame[NLEDS * 3];
    fill(frame, scale(r, pct), scale(g, pct), scale(b, pct));
    connect_device();
    take_control();
    IOReturn rc = send_frame(frame);
    disconnect_device();
    if (rc != kIOReturnSuccess) die("the controller refused the colour data.");
    return 0;
}

static int cmd_off(void) {
    uint8_t frame[NLEDS * 3];
    fill(frame, 0, 0, 0);
    connect_device();
    take_control();
    IOReturn rc = send_frame(frame);
    disconnect_device();
    if (rc != kIOReturnSuccess) die("the controller refused the colour data.");
    return 0;
}

static int cmd_release(void) {
    uint8_t base[CTRL_LEN];
    if (!load_baseline(base))
        die("no saved baseline, so the monitor's own lighting can't be restored from here. "
            "Turn the monitor off and on to hand lighting back to its menu.");
    connect_device();
    uint8_t zero[NLEDS * 3];
    fill(zero, 0, 0, 0);
    send_frame(zero);
    IOReturn rc = write_block(REG_CTRL_A, base, CTRL_LEN);
    disconnect_device();
    if (rc != kIOReturnSuccess) die("the controller refused the release command.");
    return 0;
}

static int cmd_animate(int argc, char **argv, int breathe) {
    uint8_t r = 0, g = 0, b = 0;
    int from = 2;
    if (breathe) {
        if (argc < 3 || !parse_colour(argv[2], &r, &g, &b)) {
            usage();
            return 2;
        }
        from = 3;
    }
    int pct = parse_brightness(argc, argv, from);
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    connect_device();
    take_control();
    uint8_t frame[NLEDS * 3];
    double t = 0;
    while (!g_stop) {
        if (breathe) {
            double k = (0.15 + 0.85 * (0.5 - 0.5 * cos(t * 2 * M_PI / 4.0))) * pct / 100.0;
            fill(frame, (uint8_t)(r * k), (uint8_t)(g * k), (uint8_t)(b * k));
        } else {
            for (int i = 0; i < NLEDS; i++) {
                uint8_t rr, gg, bb;
                hsv(t * 60.0 + i * (360.0 / NLEDS), 1.0, pct / 100.0, &rr, &gg, &bb);
                frame[i * 3] = rr; frame[i * 3 + 1] = gg; frame[i * 3 + 2] = bb;
            }
        }
        if (send_frame(frame) != kIOReturnSuccess) {
            disconnect_device();
            die("lost contact with the controller.");
        }
        usleep(50000);
        t += 0.05;
    }
    disconnect_device();
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) { usage(); return 2; }
    const char *c = argv[1];
    if (!strcmp(c, "--version") || !strcmp(c, "version")) { puts("evnia " EVNIA_VERSION); return 0; }
    if (!strcmp(c, "help") || !strcmp(c, "--help") || !strcmp(c, "-h")) { usage(); return 0; }
    if (!strcmp(c, "color") || !strcmp(c, "colour")) return cmd_color(argc, argv);
    if (!strcmp(c, "off")) return cmd_off();
    if (!strcmp(c, "release")) return cmd_release();
    if (!strcmp(c, "probe")) return cmd_probe();
    if (!strcmp(c, "rainbow")) return cmd_animate(argc, argv, 0);
    if (!strcmp(c, "breathe")) return cmd_animate(argc, argv, 1);
    usage();
    return 2;
}
