// SPDX-License-Identifier: AGPL-3.0-or-later
#ifndef TG_UI_G2_TOUCH_H
#define TG_UI_G2_TOUCH_H
#include <string.h>
#include "tg_ui.h"
#ifndef TG_G2_TEST_INPUT
#include <linux/input.h>
#endif
/* Goggles 2's touchpad (cyttsp5_mt, ABS_MT type B): tap = OK, swipe = a direction,
 * two-finger tap = Back. The only Linux button (gpio_keys KEY_PROG3) is Back. */
#define G2_SLOTS 10
typedef struct {
    int active, in_down, sx, sy, x, y;
    long id;
    int64_t t;
} g2_slot;
static struct {
    g2_slot s[G2_SLOTS];
    int cur, fingers, maxf, was, dropped;
    int64_t t0;
    /* The kernel keeps each slot's last absolute value: an unchanged initial position event is
     * not repeated. Remember them so a tap starting where the last one ended still has a start. */
    int last_x[G2_SLOTS], last_y[G2_SLOTS];
    unsigned char have_x[G2_SLOTS], have_y[G2_SLOTS];
} g2t;

static void g2_touch_reset(void) {
    memset(g2t.s, 0, sizeof g2t.s);
    for (int i = 0; i < G2_SLOTS; i++) {
        g2t.s[i].sx = g2t.s[i].sy = g2t.s[i].x = g2t.s[i].y = -1;
    }
    g2t.cur = g2t.fingers = g2t.maxf = g2t.was = 0;
    g2t.t0 = 0;
}

static int g2_touch_event(const struct input_event *ev, int64_t now) {
    if (ev->type == EV_SYN && ev->code == SYN_DROPPED) {
        memset(&g2t, 0, sizeof g2t);
        g2_touch_reset();
        g2t.dropped = 1;
        return 0;
    }
    if (g2t.dropped) {
        if (ev->type == EV_SYN && ev->code == SYN_REPORT) g2t.dropped = 0;
        return 0;
    }
    if (ev->type == EV_ABS) {
        int v = ev->value;
        switch (ev->code) {
        case ABS_MT_SLOT:
            if (v < 0 || v >= G2_SLOTS) {
                g2_touch_reset();
                g2t.dropped = 1;
            } else g2t.cur = v;
            break;
        case ABS_MT_TRACKING_ID: {
            g2_slot *s = &g2t.s[g2t.cur];
            if (v >= 0) {
                if (!s->active) {
                    s->active = 1;
                    s->in_down = 1;
                    s->sx = s->x = g2t.have_x[g2t.cur] ? g2t.last_x[g2t.cur] : -1;
                    s->sy = s->y = g2t.have_y[g2t.cur] ? g2t.last_y[g2t.cur] : -1;
                    s->t = now;
                    s->id = v;
                    if (++g2t.fingers > g2t.maxf) g2t.maxf = g2t.fingers;
                    if (!g2t.t0) g2t.t0 = now;
                    g2t.was = 1;
                }
            } else if (s->active) {
                s->active = 0;
                if (g2t.fingers > 0) g2t.fingers--;
            }
            break;
        }
        case ABS_MT_POSITION_X:
        case ABS_MT_POSITION_Y: {
            g2_slot *s = &g2t.s[g2t.cur];
            if (s->active) {
                if (ev->code == ABS_MT_POSITION_X) {
                    if (s->in_down || s->sx < 0) s->sx = v;
                    s->x = v;
                    g2t.last_x[g2t.cur] = v;
                    g2t.have_x[g2t.cur] = 1;
                } else {
                    if (s->in_down || s->sy < 0) s->sy = v;
                    s->y = v;
                    g2t.last_y[g2t.cur] = v;
                    g2t.have_y[g2t.cur] = 1;
                }
            }
            break;
        }
        }
    } else if (ev->type == EV_SYN && ev->code == SYN_REPORT && g2t.was && g2t.fingers == 0) {
        int key = 0;
        int64_t dt = now - g2t.t0;
        g2_slot *p = NULL;
        int moved = 0;
        for (int i = 0; i < G2_SLOTS; i++) {
            g2_slot *s = &g2t.s[i];
            if (s->sx < 0 && s->sy < 0) continue;
            if (!p) p = s;
            int dx = s->sx >= 0 && s->x >= 0 ? s->x - s->sx : 0;
            int dy = s->sy >= 0 && s->y >= 0 ? s->y - s->sy : 0;
            if (dx < 0) dx = -dx;
            if (dy < 0) dy = -dy;
            if (dx > moved) moved = dx;
            if (dy > moved) moved = dy;
        }
        if (g2t.maxf >= 2) {
            if (g2t.maxf == 2 && dt <= TG_G2_KEY_TOUCH_TAP_MS && moved <= TG_G2_KEY_TOUCH_TAP_PX) key = TG_UI_BACK;
        } else if (p) {
            int dx = p->sx >= 0 && p->x >= 0 ? p->x - p->sx : 0;
            int dy = p->sy >= 0 && p->y >= 0 ? p->y - p->sy : 0;
            int ax = dx < 0 ? -dx : dx, ay = dy < 0 ? -dy : dy;
            if (dt <= TG_G2_KEY_TOUCH_SWIPE_MS &&
                (ax >= TG_G2_KEY_TOUCH_SWIPE_PX || ay >= TG_G2_KEY_TOUCH_SWIPE_PX))
                key = ax >= ay ? (dx < 0 ? TG_UI_LEFT : TG_UI_RIGHT) : (dy < 0 ? TG_UI_UP : TG_UI_DOWN);
            else if (dt <= TG_G2_KEY_TOUCH_TAP_MS && ax <= TG_G2_KEY_TOUCH_TAP_PX && ay <= TG_G2_KEY_TOUCH_TAP_PX)
                key = TG_UI_OK;
        }
        g2_touch_reset();
        return key;
    } else if (ev->type == EV_SYN && ev->code == SYN_REPORT) {
        for (int i = 0; i < G2_SLOTS; i++) if (g2t.s[i].active) g2t.s[i].in_down = 0;
    }
    return 0;
}

#endif
