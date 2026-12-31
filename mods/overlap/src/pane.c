// SPDX-License-Identifier: AGPL-3.0-or-later
// Goggles 2, 2026-12-31. Use the core.display card API with an exclusive lease.
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include "pane.h"
#include "tg_contract.h"
#include "tg_popup.h"

struct pane {
    int lock, x, y, w, h;
    size_t len;
    tg_popup_hdr *map;
    char path[512], ram[512];
};

int pane_move(pane_t *p, int x, int y) {
    if (!p || x < 0 || y < 0 || x > TG_SCREEN_W - p->w || y > TG_SCREEN_H - p->h) return -1;
    p->x = x;
    p->y = y;
    return 0;
}

pane_t *pane_open(int w, int h, int x, int y) {
    const char *root = getenv("TG_RUN_ROOT");
    if (!root || !*root) root = TG_PATH_RUN;
    if (w < 1 || h < 1 || w > TG_SCREEN_W || h > TG_SCREEN_H) return NULL;
    pane_t *p = calloc(1, sizeof *p);
    if (!p) return NULL;
    p->w = w; p->h = h;
    p->len = sizeof(tg_popup_hdr) + (size_t)w * h * 4;
    char lock[512];
    if (pane_move(p, x, y) ||
        snprintf(lock, sizeof lock, "%s/%s", root, TG_FILE_OVERLAY_LOCK) >= (int)sizeof lock ||
        snprintf(p->path, sizeof p->path, "%s/%s", root, TG_FILE_OVERLAY) >= (int)sizeof p->path) {
        free(p);
        return NULL;
    }
    p->lock = open(lock, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (p->lock < 0 || flock(p->lock, LOCK_EX | LOCK_NB)) {
        if (p->lock >= 0) close(p->lock);
        free(p);
        return NULL;
    }
    unlink(p->path); // withdraw a stale card only after acquiring the lease
    return p;
}

static void release_map(pane_t *p) {
    if (p->map) {
        munmap(p->map, p->len);
        unlink(p->ram);
    }
}

int pane_show(pane_t *p, const uint32_t *px, int stride) {
    if (!p || !px || stride < p->w) return -1;
    if (p->map && p->x == p->map->x && p->y == p->map->y) {
        tg_popup_write_card(p->map, px, stride, 0);
        return 0;
    }
    // core.display caches placement per inode. Publish a complete new frame on a move.
    char ram[] = TG_PATH_RAM_TMP "/tg-laps.XXXXXX", tmp[540];
    int fd = mkstemp(ram);
    if (fd < 0) return -1;
#ifdef __APPLE__
    int err = ftruncate(fd, (off_t)p->len);
#else
    int err = posix_fallocate(fd, 0, (off_t)p->len);
#endif
    tg_popup_hdr *m = err ? MAP_FAILED : mmap(NULL, p->len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (m == MAP_FAILED) { unlink(ram); return -1; }
    *m = (tg_popup_hdr){ .magic=TG_POPUP_MAGIC, .w=p->w, .h=p->h, .x=p->x, .y=p->y };
    tg_popup_write_card(m, px, stride, 0);
    snprintf(tmp, sizeof tmp, "%s.laps.%ld", p->path, (long)getpid());
    int linked = symlink(ram, tmp) == 0;
    if (!linked || rename(tmp, p->path)) {
        if (linked) unlink(tmp);
        munmap(m, p->len);
        unlink(ram);
        return -1;
    }
    release_map(p);
    p->map = m;
    snprintf(p->ram, sizeof p->ram, "%s", ram);
    return 0;
}

void pane_close(pane_t *p) {
    if (!p) return;
    unlink(p->path);
    release_map(p);
    close(p->lock);
    free(p);
}
