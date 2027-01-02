/* Goggles 2, 2026-12-31. Menu toggle on Network only. Use the shared TinkerGlass HUD.
 * SPDX-License-Identifier: AGPL-3.0-or-later */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include "layout.h"
#include "log.h"
#include "look.h"
#include "olp.h"
#include "pane.h"
#include "g2_network.h"
#include "widget.h"

#define VERSION "0.4.1-g2.1"           /* mod.json's (test/run.sh checks) */
#define LOST_MS 3000            /* no state for this long while racing: NO LINK, the clock freezes */
#define GONE_MS 15000           /* no state for this long: the card goes away */
#define TICK_MS 50

static volatile sig_atomic_t g_stop;
static FILE *g_log;
static char g_run[PATH_MAX] = TG_PATH_RUN "/overlap";

void olog_open(const char *path) { g_log = fopen(path, "a"); if (g_log) setvbuf(g_log, NULL, _IOLBF, 0); }

void olog(const char *fmt, ...) {
    FILE *f = g_log ? g_log : stderr;
    time_t t = time(NULL);
    struct tm tm;
    localtime_r(&t, &tm);
    char ts[32];
    strftime(ts, sizeof ts, "%H:%M:%S", &tm);
    fprintf(f, "%s ", ts);
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
}

static int64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void on_signal(int sig) { (void)sig; g_stop = 1; }

static void path_in_run(char *out, size_t n, const char *file) { snprintf(out, n, "%s/%s", g_run, file); }

/* ---- the toggle's state file and the Home status ----------------------- */

static long running_pid(void) {
    char p[PATH_MAX], b[512];
    path_in_run(p, sizeof p, "overlap.state");
    if (tg_status_read(p, b, sizeof b) < 0) return 0;
    tg_status s;
    tg_status_parse(b, &s);
    return s.pid > 1 && s.pid != getpid() && tg_status_writer_alive(&s) ? s.pid : 0;
}

static void write_state(void) {
    char p[PATH_MAX], b[128];
    path_in_run(p, sizeof p, "overlap.state");
    tg_status_self(b, sizeof b);
    if (tg_status_store(p, b) < 0) olog("cannot write %s: %s", p, strerror(errno));
}

static void write_status(const char *tone, const char *value, const char *detail) {
    static char last[512];
    char p[PATH_MAX], b[512];
    int n = tg_status_self(b, sizeof b);
    snprintf(b + n, sizeof b - (size_t)n, "tone=%s\nvalue=%s\ndetail=%s\nshort=%s\n", tone, value, detail, value);
    if (!strcmp(b, last)) return;                      /* run/ is on flash: only on change */
    snprintf(last, sizeof last, "%s", b);
    path_in_run(p, sizeof p, "status");
    tg_status_store(p, b);
}

static void remove_files(void) {
    char p[PATH_MAX];
    path_in_run(p, sizeof p, "status"); unlink(p);
    path_in_run(p, sizeof p, "overlap.state"); unlink(p);
}

/* ---- settings ------------------------------------------------------------ */

static void layout_paths(layout_files *lf) {
    memset(lf, 0, sizeof *lf);
    const char *cfg = getenv("TG_CONFIG_FILE");
    if (cfg && *cfg) snprintf(lf->config, sizeof lf->config, "%s", cfg);
}

static int assets_dir(char *out, size_t n) {
    const char *over = getenv("OVERLAP_ASSETS");      /* host tests */
    if (over && *over) return snprintf(out, n, "%s", over) < (int)n ? 0 : -1;
    char exe[PATH_MAX];
    ssize_t len = readlink("/proc/self/exe", exe, sizeof exe - 1);
    if (len <= 0) return -1;
    exe[len] = 0;
    char *slash = strrchr(exe, '/');                   /* .../mods/overlap/bin/overlap */
    if (!slash) return -1;
    *slash = 0;
    slash = strrchr(exe, '/');
    if (!slash) return -1;
    *slash = 0;
    return snprintf(out, n, "%s/assets", exe) < (int)n ? 0 : -1;
}

/* ---- the loop -------------------------------------------------------------- */

static int open_socket(const char *iface) {
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s < 0) { olog("socket: %s", strerror(errno)); return -1; }
    fcntl(s, F_SETFD, FD_CLOEXEC);
    if (setsockopt(s, SOL_SOCKET, SO_BINDTODEVICE, iface, strlen(iface) + 1)) {
        olog("cannot bind to Network");
        close(s);
        return -1;
    }
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(OLP_PORT), .sin_addr.s_addr = htonl(INADDR_ANY) };
    if (bind(s, (struct sockaddr *)&a, sizeof a) < 0) { olog("bind :%d: %s", OLP_PORT, strerror(errno)); close(s); return -1; }
    return s;
}

static int run(void) {
    char dir[PATH_MAX];
    widget_fonts fonts;
    if (assets_dir(dir, sizeof dir) < 0 || widget_fonts_load(&fonts, dir) < 0) { olog("fonts missing in %s", dir); return 1; }
    g2_link link;
    if (!get_link(&link)) { olog("turn Network on first"); widget_fonts_free(&fonts); return 1; }
    int sock = open_socket(link.iface);
    if (sock < 0) { widget_fonts_free(&fonts); return 1; }
    write_state();
    write_status("blue", "Waiting", "open OverLap's race screen on the phone");
    olog("listening on UDP %d (version %s)", OLP_PORT, VERSION);

    static uint32_t px[WIDGET_W * WIDGET_H];
    canvas_t canvas = { WIDGET_W, WIDGET_H, WIDGET_W, px };
    olp_state last;
    int have = 0;
    int64_t got_at = 0, event_at = 0;
    char phone[INET_ADDRSTRLEN] = "";
    pane_t *pane = NULL;
    int64_t pane_retry_at = 0;
    look_t shown;
    memset(&shown, 0, sizeof shown);
    layout_files lf;
    layout_paths(&lf);
    olp_look lk;
    layout_load(&lf, &lk);
    look_latch latch;
    memset(&latch, 0, sizeof latch);
    int x, y, redraw = 0, pane_result = 0;
    widget_place(&lk, 0, &x, &y);

    int64_t check_at = 0;
    while (!g_stop) {
        if (now_ms() >= check_at) {
            g2_link current;
            if (!get_link(&current) || current.pid != link.pid || current.start != link.start ||
                strcmp(current.iface, link.iface)) break;
            check_at = now_ms() + TG_NETWORK_HOLD_POLL_MS;
        }
        struct pollfd pfd = { .fd = sock, .events = POLLIN };
        int pr = poll(&pfd, 1, TICK_MS);
        int64_t now = now_ms();
        if (pr > 0 && (pfd.revents & POLLIN)) {
            char buf[OLP_MAX + 1], out[OLP_MAX];
            struct sockaddr_in from;
            socklen_t fl = sizeof from;
            ssize_t n = recvfrom(sock, buf, OLP_MAX, 0, (struct sockaddr *)&from, &fl);
            olp_state st;
            olp_look got;
            olp_kind k = n > 0 ? olp_parse(buf, (size_t)n, &st, &got) : OLP_NONE;
            olp_look before = lk;
            int len = -1;
            if (k == OLP_HELLO) len = olp_here(out, sizeof out, VERSION);
            else if (k == OLP_BYE) { have = 0; olog("phone left the race screen"); }   /* a result card keeps its time */
            else if (k == OLP_STATE) {
                if (olp_is_newer(&last, have, &st)) {
                    if (!have || last.sid != st.sid) {
                        inet_ntop(AF_INET, &from.sin_addr, phone, sizeof phone);
                        olog("phone %s, session %u", phone, st.sid);
                    }
                    if (!have || st.sid != last.sid || st.phase != last.phase)
                        olog("state: phase %d, %d laps%s", (int)st.phase, st.laps, st.phase == OLP_RESULT ? " (result card)" : "");
                    if (!have || st.sid != last.sid || st.phase != last.phase || st.laps != last.laps || st.land != last.land)
                        event_at = now;                    /* a crossing, a new phase, the Land call: show the card again */
                    last = st; have = 1; got_at = now;
                    look_latch_feed(&latch, &st, now);
                    layout_load(&lf, &lk);             /* the goggles' own setting, changed since */
                }
                len = olp_ack(out, sizeof out, st.seq, pane != NULL, lk.ver);
            }
            else if (k == OLP_LOOK) {
                if (memcmp(&got, &lk, sizeof got)) {
                    lk = got;
                    olog("layout %u: %s %s, opacity %d", lk.ver, olp_anchor_name(lk.anchor),
                         lk.size == OLP_SIZE_COMPACT ? "compact" : "standard", lk.opacity);
                }
                len = olp_ack(out, sizeof out, 0, pane != NULL, lk.ver);
            }
            if (memcmp(&before, &lk, sizeof lk)) {     /* a new layout: move, or reopen at another size */
                int nx, ny;
                widget_place(&lk, pane_result, &nx, &ny);
                if (pane && before.size != lk.size && !pane_result) { pane_close(pane); pane = NULL; pane_retry_at = 0; }
                else if (pane && (nx != x || ny != y)) pane_move(pane, nx, ny);
                x = nx; y = ny;
                redraw = 1;
            }
            if (len > 0) sendto(sock, out, (size_t)len, 0, (struct sockaddr *)&from, fl);
        }

        int64_t age = have ? now - got_at : 0;
        if (have && age > GONE_MS) { have = 0; olog("no state for %d s: hiding", GONE_MS / 1000); }
        look_t look;
        const olp_state *result = look_latch_result(&latch, now);
        if (result) look_build(result, 0, 0, lk.show, &look);
        else if (have && last.phase == OLP_RESULT) look_build(NULL, 0, 0, lk.show, &look);   /* shown its 10 s */
        else look_build(have ? &last : NULL, age, have && last.phase == OLP_RACING && age > LOST_MS, lk.show, &look);
        if (look_held_back(&look, now - event_at)) memset(&look, 0, sizeof look);

        int want_pane = look.visible;
        if (pane && look.result != pane_result) {     /* the result card is taller: another pane */
            olog("pane: reopening for the %s card", look.result ? "result" : "lap");
            pane_close(pane); pane = NULL; pane_retry_at = 0;
        }
        if (want_pane && !pane && now >= pane_retry_at) {
            int pw, ph;
            pane_result = look.result;
            widget_size(lk.size, pane_result, &pw, &ph);
            widget_place(&lk, pane_result, &x, &y);
            pane = pane_open(pw, ph, x, y);
            if (!pane) { pane_retry_at = now + 5000;  }   /* Shared overlay busy: try again later */
            memset(&shown, 0, sizeof shown);
            redraw = 1;
        } else if (!want_pane && pane) {
            pane_close(pane); pane = NULL;
        }
        if (pane && (redraw || !look_equal(&look, &shown))) {
            widget_draw(&canvas, &fonts, &look, &lk);
            if (pane_show(pane, px, WIDGET_W) == 0) { shown = look; redraw = 0; }
            else { pane_close(pane); pane = NULL; pane_retry_at = now + 5000; }
        }

        if (!have && !result) write_status("blue", "Waiting", "open OverLap's race screen on the phone");
        else if (!want_pane) write_status("blue", "Waiting", "Between events");
        else if (!pane) write_status("amber", "No pane", "Shared overlay unavailable");
        else if (age > LOST_MS && last.phase == OLP_RACING) write_status("amber", "No link", phone);
        else write_status("green", "Showing", phone);
    }
    if (pane) pane_close(pane);
    close(sock);
    widget_fonts_free(&fonts);
    remove_files();
    olog("stopped");
    return 0;
}

int main(int argc, char **argv) {
    const char *cmd = argc > 1 ? argv[1] : "run";
    const char *rd = getenv("TG_RUN_DIR");
    if (rd && *rd) snprintf(g_run, sizeof g_run, "%s", rd);
    char logp[PATH_MAX];
    path_in_run(logp, sizeof logp, "overlap.log");

    long other = running_pid();
    if (!strcmp(cmd, "stop") || (!strcmp(cmd, "toggle") && other)) {
        if (other) kill((pid_t)other, SIGTERM);
        return 0;
    }
    if (strcmp(cmd, "run") && strcmp(cmd, "toggle")) {
        fprintf(stderr, "usage: overlap [toggle|run|stop]\n");
        return 2;
    }
    if (other) { fprintf(stderr, "already running (pid %ld)\n", other); return 1; }
    olog_open(logp);
    struct sigaction sa = { .sa_handler = on_signal };
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);
    return run();
}
