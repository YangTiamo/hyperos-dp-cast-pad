/*
 * dp_trackpad.c - Screen-Off Touchpad / Mouse Engine for DP Cast Helper
 *
 * Exclusively grabs the phone touchscreen (EVIOCGRAB) while phone OLED is off
 * during DP casting, and translates finger gestures into a virtual uinput
 * mouse pointer (mirrored onto external display):
 *   - 1-finger move            : move cursor ONLY (zero accidental touch/drag)
 *   - 1-finger tap (<300ms)    : left click (BTN_LEFT) with 0ms delay
 *   - 1-finger hold (>=420ms)  : press & hold BTN_LEFT (long-press OR drag slider),
 *                                releases on finger lift
 *   - 2-finger slide           : vertical/horizontal scroll wheel (REL_WHEEL/HWHEEL)
 *   - 2-finger tap (<300ms)    : right click (BTN_RIGHT -> Android Back)
 *
 * Safety guarantees:
 *   - EVIOCGRAB is owned by this process's fd; kernel auto-releases immediately on exit/kill.
 *   - Built-in watchdog checks black_active flag, DP connection, and DSI DPMS every 250ms;
 *     auto-exits and releases touchscreen immediately if black mode ends or DP unplugs.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static void vibrate_async(const char *ms_str) {
    pid_t pid = fork();
    if (pid == 0) {
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, 0);
            dup2(devnull, 1);
            dup2(devnull, 2);
            if (devnull > 2) close(devnull);
        }
        execl("/system/bin/cmd", "cmd", "vibrator_manager", "synced", "oneshot", ms_str, (char *)NULL);
        _exit(127);
    }
}

static bool is_touch_currently_down(int ev_fd) {
    uint8_t keybits[(KEY_MAX + 7) / 8];
    memset(keybits, 0, sizeof(keybits));
    if (ioctl(ev_fd, EVIOCGKEY(sizeof(keybits)), keybits) < 0) {
        return false;
    }
    return (keybits[BTN_TOUCH / 8] & (1U << (BTN_TOUCH % 8))) != 0;
}

#define MAX_SLOTS 10
#define STATE_DIR_DEFAULT "/data/adb/dp_cast_helper/state"
#define CFG_FILE_DEFAULT  "/data/adb/dp_cast_helper/config.prop"
#define DSI_DPMS_PATH     "/sys/class/drm/card0-DSI-1/dpms"

/* Xiaomi 15 Pro touch range: 0..143999 (X), 0..319999 (Y) -> 100 units = 1 phys px */
/* Dynamically normalized using EVIOCGABS so it works on any screen resolution! */

static volatile sig_atomic_t g_running = 1;

static void on_signal(int sig) {
    (void)sig;
    g_running = 0;
}

static uint64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL;
}

static void emit(int fd, uint16_t type, uint16_t code, int32_t value) {
    struct input_event ie;
    memset(&ie, 0, sizeof(ie));
    ie.type = type;
    ie.code = code;
    ie.value = value;
    ssize_t r = write(fd, &ie, sizeof(ie));
    (void)r;
}

static void emit_syn(int fd) {
    emit(fd, EV_SYN, SYN_REPORT, 0);
}

static int read_first_line(const char *path, char *buf, size_t sz) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, sz - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = '\0';
    for (ssize_t i = 0; i < n; i++) {
        if (buf[i] == '\n' || buf[i] == '\r') {
            buf[i] = '\0';
            break;
        }
    }
    return 0;
}

static bool is_dp_connected(void) {
    glob_t g;
    bool ok = false;
    if (glob("/sys/class/drm/card*-DP-*/status", 0, NULL, &g) == 0) {
        char buf[32];
        for (size_t i = 0; i < g.gl_pathc; i++) {
            if (read_first_line(g.gl_pathv[i], buf, sizeof(buf)) == 0 &&
                strcmp(buf, "connected") == 0) {
                ok = true;
                break;
            }
        }
        globfree(&g);
    }
    return ok;
}

static bool is_dsi_on(void) {
    char buf[32];
    if (read_first_line(DSI_DPMS_PATH, buf, sizeof(buf)) != 0) {
        return true; /* if node unavailable, don't spuriously exit */
    }
    return strcmp(buf, "On") == 0;
}

static int read_phone_rot(const char *state_dir) {
    char path[256], buf[16];
    snprintf(path, sizeof(path), "%s/phone_rot", state_dir);
    if (read_first_line(path, buf, sizeof(buf)) == 0) {
        int r = atoi(buf);
        if (r >= 0 && r <= 3) return r;
    }
    return 0;
}

typedef struct {
    int speed_pct;      /* 50..250, default 110 */
    int follow_rot;     /* 1 = rotate cursor axes with phone_rot, 0 = fixed portrait */
    int scroll_invert;  /* 0 = natural scroll, 1 = classic scroll */
    int hold_drag;      /* 1 = hold 420ms enters left-button hold/drag */
} TrackpadConfig;

static void load_tp_config(const char *cfg_file, TrackpadConfig *cfg) {
    cfg->speed_pct = 110;
    cfg->follow_rot = 1;
    cfg->scroll_invert = 0;
    cfg->hold_drag = 1;

    FILE *fp = fopen(cfg_file, "r");
    if (!fp) return;
    char line[256];
    while (fgets(line, sizeof(line), fp)) {
        if (line[0] == '#' || line[0] == '\n' || line[0] == '\r') continue;
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = '\0';
        char *k = line;
        char *v = eq + 1;
        /* trim trailing */
        char *p = v;
        while (*p && *p != '#' && *p != '\n' && *p != '\r' && *p != ' ' && *p != '\t') p++;
        *p = '\0';

        if (strcmp(k, "TRACKPAD_SPEED") == 0) {
            int val = atoi(v);
            if (val >= 40 && val <= 300) cfg->speed_pct = val;
        } else if (strcmp(k, "TRACKPAD_FOLLOW_ROT") == 0) {
            cfg->follow_rot = atoi(v) ? 1 : 0;
        } else if (strcmp(k, "TRACKPAD_SCROLL_INVERT") == 0) {
            cfg->scroll_invert = atoi(v) ? 1 : 0;
        } else if (strcmp(k, "TRACKPAD_HOLD_DRAG") == 0) {
            cfg->hold_drag = atoi(v) ? 1 : 0;
        }
    }
    fclose(fp);
}

static int create_uinput_mouse(void) {
    int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    if (fd < 0) {
        perror("open /dev/uinput");
        return -1;
    }

    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_KEYBIT, BTN_LEFT);
    ioctl(fd, UI_SET_KEYBIT, BTN_RIGHT);
    ioctl(fd, UI_SET_KEYBIT, BTN_MIDDLE);

    ioctl(fd, UI_SET_EVBIT, EV_REL);
    ioctl(fd, UI_SET_RELBIT, REL_X);
    ioctl(fd, UI_SET_RELBIT, REL_Y);
    ioctl(fd, UI_SET_RELBIT, REL_WHEEL);
    ioctl(fd, UI_SET_RELBIT, REL_HWHEEL);

    struct uinput_setup usetup;
    memset(&usetup, 0, sizeof(usetup));
    usetup.id.bustype = BUS_VIRTUAL;
    usetup.id.vendor = 0x18d1;
    usetup.id.product = 0x4ee8;
    usetup.id.version = 1;
    snprintf(usetup.name, UINPUT_MAX_NAME_SIZE, "DP-Cast-Trackpad");

    if (ioctl(fd, UI_DEV_SETUP, &usetup) < 0) {
        perror("UI_DEV_SETUP");
        close(fd);
        return -1;
    }
    if (ioctl(fd, UI_DEV_CREATE) < 0) {
        perror("UI_DEV_CREATE");
        close(fd);
        return -1;
    }
    return fd;
}

typedef struct {
    int32_t tracking_id; /* -1 when inactive */
    int32_t x;
    int32_t y;
    int32_t prev_x;
    int32_t prev_y;
    bool has_x;
    bool has_y;
    bool prev_valid;
} Slot;

static void map_delta_by_rot(double raw_dx, double raw_dy, int rot, double *out_dx, double *out_dy) {
    switch (rot) {
        case 1: /* 90 deg CCW landscape: earpiece left, USB-C right */
            *out_dx = raw_dy;
            *out_dy = -raw_dx;
            break;
        case 2: /* 180 deg upside-down portrait */
            *out_dx = -raw_dx;
            *out_dy = -raw_dy;
            break;
        case 3: /* 270 deg CCW (90 CW) reverse landscape */
            *out_dx = -raw_dy;
            *out_dy = raw_dx;
            break;
        default: /* 0 deg portrait */
            *out_dx = raw_dx;
            *out_dy = raw_dy;
            break;
    }
}

int main(int argc, char **argv) {
    const char *ev_path = (argc >= 2) ? argv[1] : "/dev/input/event7";
    const char *state_dir = (argc >= 3) ? argv[2] : STATE_DIR_DEFAULT;
    const char *cfg_file = (argc >= 4) ? argv[3] : CFG_FILE_DEFAULT;

    signal(SIGTERM, on_signal);
    signal(SIGINT, on_signal);
    signal(SIGHUP, on_signal);
    signal(SIGCHLD, SIG_IGN);

    char black_flag[256];
    snprintf(black_flag, sizeof(black_flag), "%s/black_active", state_dir);

    if (access(black_flag, F_OK) != 0 || !is_dp_connected()) {
        fprintf(stderr, "dp_trackpad: black_active not set or DP disconnected, exiting\n");
        return 1;
    }

    int ev_fd = open(ev_path, O_RDONLY | O_NONBLOCK);
    if (ev_fd < 0) {
        perror("open touch event");
        return 1;
    }

    /* Read touchscreen axis scale to convert raw units to normalized display pixels (1440x3200 scale) */
    struct input_absinfo abs_x = {0}, abs_y = {0};
    double scale_x = 0.01; /* fallback for 0..143999 -> 1440px */
    double scale_y = 0.01; /* fallback for 0..319999 -> 3200px */
    if (ioctl(ev_fd, EVIOCGABS(ABS_MT_POSITION_X), &abs_x) == 0 && abs_x.maximum > 0) {
        scale_x = 1440.0 / (double)abs_x.maximum;
    }
    if (ioctl(ev_fd, EVIOCGABS(ABS_MT_POSITION_Y), &abs_y) == 0 && abs_y.maximum > 0) {
        scale_y = 3200.0 / (double)abs_y.maximum;
    }

    int ui_fd = create_uinput_mouse();
    if (ui_fd < 0) {
        close(ev_fd);
        return 1;
    }

    /* Wait briefly if finger is still lifting off the WebUI button so Android never sees a stuck touch */
    for (int w = 0; w < 40 && g_running; w++) {
        if (!is_touch_currently_down(ev_fd)) break;
        usleep(20000);
    }

    /* Grab touchscreen exclusively so raw touches never trigger Android screen drags */
    if (ioctl(ev_fd, EVIOCGRAB, 1) < 0) {
        perror("EVIOCGRAB");
        ioctl(ui_fd, UI_DEV_DESTROY);
        close(ui_fd);
        close(ev_fd);
        return 1;
    }

    /* Wake mouse pointer cursor immediately on screen */
    usleep(180000);
    emit(ui_fd, EV_REL, REL_X, 1);
    emit_syn(ui_fd);
    usleep(15000);
    emit(ui_fd, EV_REL, REL_X, -1);
    emit_syn(ui_fd);

    TrackpadConfig cfg;
    load_tp_config(cfg_file, &cfg);
    int phone_rot = cfg.follow_rot ? read_phone_rot(state_dir) : 0;

    Slot slots[MAX_SLOTS];
    for (int i = 0; i < MAX_SLOTS; i++) {
        slots[i].tracking_id = -1;
        slots[i].has_x = false;
        slots[i].has_y = false;
        slots[i].prev_valid = false;
    }
    int cur_slot = 0;

    /* Gesture tracking state */
    int prev_active_count = 0;
    int max_fingers = 0;
    uint64_t gesture_start_ms = 0;
    double total_move_px = 0.0;
    bool moved_past_deadzone = false;
    bool hold_left_down = false;

    double acc_x = 0.0, acc_y = 0.0;
    double scroll_acc_y = 0.0, scroll_acc_x = 0.0;

    /* Tuning thresholds (in ~1440x3200 px units; on 521ppi screen, 1mm ~= 20.5px) */
    const double TAP_MAX_MOVE_PX   = 55.0;   /* ~2.7mm jitter allowance for tap / hold */
    const double MOVE_DEADZONE_PX  = 18.0;   /* ~0.9mm stabilizer so tapping doesn't nudge cursor */
    const uint64_t TAP_MAX_MS      = 300;
    const uint64_t HOLD_TRIGGER_MS = 420;
    const double SCROLL_STEP_PX    = 75.0;   /* pixels per wheel notch */

    uint64_t last_watchdog_ms = now_ms();
    struct pollfd pfd;
    pfd.fd = ev_fd;
    pfd.events = POLLIN;

    while (g_running) {
        int timeout = (prev_active_count == 1 && !moved_past_deadzone && !hold_left_down && cfg.hold_drag) ? 40 : 250;
        int pr = poll(&pfd, 1, timeout);

        uint64_t now = now_ms();

        /* Periodic safety watchdog & config/rotation refresh */
        if (now - last_watchdog_ms >= 350) {
            last_watchdog_ms = now;
            if (access(black_flag, F_OK) != 0 || !is_dp_connected() || !is_dsi_on()) {
                break;
            }
            load_tp_config(cfg_file, &cfg);
            phone_rot = cfg.follow_rot ? read_phone_rot(state_dir) : 0;
        }

        /* Check stationary long-press -> engage BTN_LEFT hold/drag */
        if (cfg.hold_drag &&
            prev_active_count == 1 &&
            max_fingers == 1 &&
            !moved_past_deadzone &&
            !hold_left_down &&
            gesture_start_ms > 0 &&
            (now - gesture_start_ms) >= HOLD_TRIGGER_MS) {
            hold_left_down = true;
            emit(ui_fd, EV_KEY, BTN_LEFT, 1);
            emit_syn(ui_fd);
            /* Subtle haptic confirmation */
            vibrate_async("22");
        }

        if (pr <= 0) continue;

        struct input_event evs[64];
        ssize_t nbytes = read(ev_fd, evs, sizeof(evs));
        if (nbytes <= 0) {
            if (errno == EAGAIN || errno == EINTR) continue;
            break;
        }

        int nev = (int)(nbytes / (ssize_t)sizeof(struct input_event));
        for (int i = 0; i < nev; i++) {
            struct input_event *e = &evs[i];
            if (e->type == EV_ABS) {
                switch (e->code) {
                    case ABS_MT_SLOT:
                        if (e->value >= 0 && e->value < MAX_SLOTS) cur_slot = e->value;
                        break;
                    case ABS_MT_TRACKING_ID:
                        slots[cur_slot].tracking_id = e->value;
                        if (e->value == -1) {
                            slots[cur_slot].has_x = false;
                            slots[cur_slot].has_y = false;
                            slots[cur_slot].prev_valid = false;
                        } else {
                            slots[cur_slot].prev_valid = false;
                        }
                        break;
                    case ABS_MT_POSITION_X:
                        slots[cur_slot].x = e->value;
                        slots[cur_slot].has_x = true;
                        break;
                    case ABS_MT_POSITION_Y:
                        slots[cur_slot].y = e->value;
                        slots[cur_slot].has_y = true;
                        break;
                    default:
                        break;
                }
            } else if (e->type == EV_SYN && e->code == SYN_REPORT) {
                int active_indices[MAX_SLOTS];
                int active_count = 0;
                for (int s = 0; s < MAX_SLOTS; s++) {
                    if (slots[s].tracking_id >= 0) {
                        active_indices[active_count++] = s;
                    }
                }

                /* Gesture start: 0 -> N fingers */
                if (prev_active_count == 0 && active_count > 0) {
                    gesture_start_ms = now;
                    max_fingers = active_count;
                    total_move_px = 0.0;
                    moved_past_deadzone = false;
                    acc_x = 0.0;
                    acc_y = 0.0;
                    scroll_acc_x = 0.0;
                    scroll_acc_y = 0.0;
                    /* Refresh rotation right when finger touches down */
                    phone_rot = cfg.follow_rot ? read_phone_rot(state_dir) : 0;
                }

                if (active_count > max_fingers) {
                    max_fingers = active_count;
                }

                /* Compute frame delta across currently active valid fingers */
                double sum_dx = 0.0, sum_dy = 0.0;
                int moved_cnt = 0;
                for (int k = 0; k < active_count; k++) {
                    Slot *sl = &slots[active_indices[k]];
                    if (sl->has_x && sl->has_y) {
                        if (sl->prev_valid) {
                            sum_dx += (double)(sl->x - sl->prev_x) * scale_x;
                            sum_dy += (double)(sl->y - sl->prev_y) * scale_y;
                            moved_cnt++;
                        }
                        sl->prev_x = sl->x;
                        sl->prev_y = sl->y;
                        sl->prev_valid = true;
                    }
                }

                if (moved_cnt > 0) {
                    double avg_raw_dx = sum_dx / (double)moved_cnt;
                    double avg_raw_dy = sum_dy / (double)moved_cnt;
                    double dx = 0.0, dy = 0.0;
                    map_delta_by_rot(avg_raw_dx, avg_raw_dy, phone_rot, &dx, &dy);

                    double step = hypot(dx, dy);
                    total_move_px += step;
                    if (total_move_px > MOVE_DEADZONE_PX) {
                        moved_past_deadzone = true;
                    }

                    if (active_count == 1 && (max_fingers == 1 || hold_left_down)) {
                        /* Single-finger cursor move (or dragging while BTN_LEFT held) */
                        if (moved_past_deadzone || hold_left_down) {
                            double spd = (double)cfg.speed_pct / 100.0;
                            double clamped = (step > 30.0) ? 30.0 : step;
                            double gain = spd * (0.72 + 0.042 * clamped);
                            acc_x += dx * gain;
                            acc_y += dy * gain;

                            int ix = (int)trunc(acc_x);
                            int iy = (int)trunc(acc_y);
                            if (ix != 0 || iy != 0) {
                                acc_x -= (double)ix;
                                acc_y -= (double)iy;
                                if (ix != 0) emit(ui_fd, EV_REL, REL_X, ix);
                                if (iy != 0) emit(ui_fd, EV_REL, REL_Y, iy);
                                emit_syn(ui_fd);
                            }
                        }
                    } else if (active_count == 2 && !hold_left_down) {
                        /* Two-finger scroll wheel */
                        if (moved_past_deadzone) {
                            double dir = cfg.scroll_invert ? -1.0 : 1.0;
                            /* Natural scroll: finger slides UP (-dy) -> scroll down (-REL_WHEEL) */
                            scroll_acc_y += dy * dir;
                            scroll_acc_x += dx * dir;

                            int wy = (int)trunc(scroll_acc_y / SCROLL_STEP_PX);
                            int wx = (int)trunc(scroll_acc_x / SCROLL_STEP_PX);
                            if (wy != 0 || wx != 0) {
                                scroll_acc_y -= (double)wy * SCROLL_STEP_PX;
                                scroll_acc_x -= (double)wx * SCROLL_STEP_PX;
                                if (wy != 0) emit(ui_fd, EV_REL, REL_WHEEL, wy);
                                if (wx != 0) emit(ui_fd, EV_REL, REL_HWHEEL, -wx);
                                emit_syn(ui_fd);
                            }
                        }
                    }
                }

                /* Gesture end: all fingers lifted */
                if (prev_active_count > 0 && active_count == 0) {
                    uint64_t dur = (gesture_start_ms > 0) ? (now - gesture_start_ms) : 9999;

                    if (hold_left_down) {
                        emit(ui_fd, EV_KEY, BTN_LEFT, 0);
                        emit_syn(ui_fd);
                        hold_left_down = false;
                    } else if (dur <= TAP_MAX_MS && total_move_px <= TAP_MAX_MOVE_PX) {
                        if (max_fingers == 1) {
                            /* Single-finger tap -> Left Click */
                            emit(ui_fd, EV_KEY, BTN_LEFT, 1);
                            emit_syn(ui_fd);
                            usleep(22000);
                            emit(ui_fd, EV_KEY, BTN_LEFT, 0);
                            emit_syn(ui_fd);
                        } else if (max_fingers == 2) {
                            /* Two-finger tap -> Right Click (Android Back) */
                            emit(ui_fd, EV_KEY, BTN_RIGHT, 1);
                            emit_syn(ui_fd);
                            usleep(22000);
                            emit(ui_fd, EV_KEY, BTN_RIGHT, 0);
                            emit_syn(ui_fd);
                        }
                    }

                    max_fingers = 0;
                    gesture_start_ms = 0;
                    total_move_px = 0.0;
                    moved_past_deadzone = false;
                }

                prev_active_count = active_count;
            }
        }
    }

    /* Clean release */
    if (hold_left_down) {
        emit(ui_fd, EV_KEY, BTN_LEFT, 0);
        emit_syn(ui_fd);
    }
    ioctl(ev_fd, EVIOCGRAB, 0);
    ioctl(ui_fd, UI_DEV_DESTROY);
    close(ui_fd);
    close(ev_fd);
    return 0;
}
