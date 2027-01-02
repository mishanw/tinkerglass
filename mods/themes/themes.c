/* SPDX-License-Identifier: AGPL-3.0-or-later */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

#include "tg.h"
#include "palette.h"

TG_MOD("themes");


/* Goggles 2, 2026-12-31. Publish console themes without interposing DJI drawing functions. */
static const tg_host *H;
static int g_ready;
typedef struct { int index, dark; tg_palette custom; } theme_choice;
static pthread_mutex_t g_choice_lock = PTHREAD_MUTEX_INITIALIZER;

/* A palette without shapes goes out as a version 1 file, which every console that has palettes reads. */
static void publish_palette(const tg_host *host, const tg_palette *p, const tg_style *style) {
    static const tg_style none;
    if (!host || !host->path) return;
    char dir[512], path[544], tmp[576];
    if (host->path(TG_PATH_KIND_RUN, "ui", dir, sizeof dir) < 0) return;
    snprintf(path, sizeof path, "%s/palette", dir);
    if (!p) {
        unlink(path);
        return;
    }
    if (!style) style = &none;
    int styled = memcmp(style, &none, sizeof none) != 0;
    if (mkdir(dir, 0755) < 0 && errno != EEXIST) {
        TG_LOG(host, TG_ERROR, "cannot create %s: %s", dir, strerror(errno));
        return;
    }
    tg_style_file f = { .head = { .magic = TG_PALETTE_MAGIC, .palette = *p,
                                  .version = styled ? TG_PALETTE_VERSION_STYLED : TG_PALETTE_VERSION },
                        .style = *style };
    snprintf(tmp, sizeof tmp, "%s.tmp.XXXXXX", path);
    int fd = mkstemp(tmp);
    if (fd >= 0 && (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fchmod(fd, 0644) < 0)) {
        close(fd);
        unlink(tmp);
        return;
    }
    if (fd < 0) {
        TG_LOG(host, TG_ERROR, "cannot write %s: %s", path, strerror(errno));
        return;
    }
    const unsigned char *buf = (const unsigned char *)&f;
    size_t left = styled ? sizeof f : sizeof f.head;
    while (left) {
        ssize_t w = write(fd, buf, left);
        if (w <= 0) {
            if (w < 0 && errno == EINTR) continue;
            close(fd); unlink(tmp);
            TG_LOG(host, TG_ERROR, "cannot write %s: %s", path, strerror(errno));
            return;
        }
        buf += w;
        left -= (size_t)w;
    }
    int synced = fsync(fd);
    if (close(fd) < 0 || synced < 0 || rename(tmp, path) < 0) {
        unlink(tmp);
        TG_LOG(host, TG_ERROR, "cannot install %s: %s", path, strerror(errno));
        return;
    }
}

static void publish_choice(const tg_host *host, const theme_choice *c) {
    const tg_style *style = NULL;
    const tg_palette *p = !strcmp(THEME_NAMES[c->index], "Custom") ? &c->custom
                          : theme_console(THEME_NAMES[c->index], c->dark, &style);
    publish_palette(host, p, style);
}

static int read_custom_file(const tg_host *host, char buf[TG_THEME_ROLES_COUNT][32], const char *colors[TG_THEME_ROLES_COUNT]) {
    for (int i = 0; i < TG_THEME_ROLES_COUNT; i++) {
        snprintf(buf[i], 32, "#%06x", THEME_PALETTES[0].color[i] & 0xffffffu);
        colors[i] = buf[i];
    }
    if (!host->path) return 0;
    char dir[512], path[544], text[4096];
    if (host->path(TG_PATH_KIND_DATA, NULL, dir, sizeof dir) < 0) return 0;
    snprintf(path, sizeof path, "%s/custom.conf", dir);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return errno == ENOENT ? 0 : -1;
    size_t got = 0;
    while (got + 1 < sizeof text) {
        ssize_t r = read(fd, text + got, sizeof text - 1 - got);
        if (r < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return -1;
        }
        if (r == 0) break;
        got += (size_t)r;
    }
    char extra;
    ssize_t more = read(fd, &extra, 1);
    close(fd);
    if (more != 0) return -1;
    text[got] = 0;

    char *p = text;
    while (*p) {
        char *eol = strchr(p, '\n');
        if (eol) *eol++ = 0;
        else eol = p + strlen(p);
        size_t len = strlen(p);
        if (len && p[len - 1] == '\r') p[--len] = 0;
        while (*p == ' ' || *p == '\t') p++;
        if (*p && *p != '#') {
            char *eq = strchr(p, '=');
            if (!eq) return -1;
            *eq++ = 0;
            for (int i = 0; i < TG_THEME_ROLES_COUNT; i++) {
                if (!strcmp(p, THEME_ROLES[i])) {
                    snprintf(buf[i], 32, "%s", eq);
                    break;
                }
            }
        }
        p = eol;
    }
    return 0;
}

static int read_choice(const tg_host *host, theme_choice *choice, int fallback_invalid) {
    char name[96] = "", dark[8] = "";
    if (!host->cfg_get || host->cfg_get(NULL, "palette", name, sizeof name) < 0 ||
        host->cfg_get(NULL, "dark", dark, sizeof dark) < 0) {
        TG_LOG(host, TG_ERROR, "theme settings unavailable");
        return -1;
    }
    choice->dark = dark[0] != '0';
    for (int i = 0; i < TG_THEME_NAMES_COUNT; i++) {
        if (strcmp(name, THEME_NAMES[i])) continue;
        if (!strcmp(name, "Custom")) {
            char buf[TG_THEME_ROLES_COUNT][32];
            const char *colors[TG_THEME_ROLES_COUNT];
            const char *bad = read_custom_file(host, buf, colors) < 0 ? "custom.conf"
                              : theme_custom_palette(&choice->custom, colors);
            if (bad) {
                TG_LOG(host, fallback_invalid ? TG_WARN : TG_ERROR,
                       "invalid custom color %s (expected #RRGGBB)", bad);
                if (!fallback_invalid) return -1;
                choice->index = 0;
                choice->custom = THEME_PALETTES[0];
                return 0;
            }
        }
        choice->index = i;
        return 0;
    }
    TG_LOG(host, TG_ERROR, "unknown palette %s", name);
    return -1;
}


__attribute__((visibility("default")))
void tg_mod_changed(int what) {
    if (!(what & (TG_CHANGED_CONFIG | TG_CHANGED_DATA)) || !__atomic_load_n(&g_ready, __ATOMIC_ACQUIRE)) return;
    pthread_mutex_lock(&g_choice_lock);
    theme_choice choice = {0};
    if (!read_choice(H, &choice, 0)) publish_choice(H, &choice);
    pthread_mutex_unlock(&g_choice_lock);
}

__attribute__((visibility("default")))
int tg_mod_init(const tg_host *host) {
    theme_choice choice = {0};
    if (!host || read_choice(host, &choice, 1) < 0) return -1;
    H = host;
    publish_choice(host, &choice);
    __atomic_store_n(&g_ready, 1, __ATOMIC_RELEASE);
    return 0;
}
