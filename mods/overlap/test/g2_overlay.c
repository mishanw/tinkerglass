// SPDX-License-Identifier: AGPL-3.0-or-later
#include <assert.h>
#include "../src/pane.c"
#include "../src/g2_network.h"
int main(void) {
    assert(setenv("TG_RUN_ROOT", ".", 1) == 0);
    assert(mkdir("display",0700)==0 && mkdir("network",0700)==0);
    g2_link net;
    assert(!get_link(&net));
    FILE *f = fopen("network/network.state", "w");
    assert(f);
    fputs("state=up\npid=1\nstart=42\ninterface=wlan0\n", f);
    fclose(f);
    assert(!get_link(&net));
    int other = open(TG_FILE_OVERLAY_LOCK, O_RDWR|O_CREAT, 0600);
    assert(other >= 0 && !flock(other, LOCK_EX|LOCK_NB));
    f = fopen(TG_FILE_OVERLAY, "w");
    assert(f);
    fputc('A',f); fclose(f);
    assert(!pane_open(4,4,1,1));
    f = fopen(TG_FILE_OVERLAY,"r");
    assert(f && fgetc(f)=='A');
    fclose(f);
    close(other);
    assert(!pane_open(2,2,TG_SCREEN_W-1,5));
    pane_t *p = pane_open(2,2,10,11);
    assert(p);
    uint32_t px[4] = {0xffffffff,0,0,0};
    assert(!pane_show(p,px,2));
    assert(!pane_open(2,2,20,20));
    struct stat old, fresh;
    assert(!stat(TG_FILE_OVERLAY,&old));
    assert(tg_popup_begin(p->map) && tg_popup_pixels(p->map)[0] == px[0]);
    assert(!pane_move(p,42,43) && !pane_show(p,px,2));
    assert(!stat(TG_FILE_OVERLAY,&fresh) && old.st_ino != fresh.st_ino);
    assert(p->map->x==42 && p->map->y==43 && tg_popup_begin(p->map));
    pane_close(p);
    assert(lstat(TG_FILE_OVERLAY,&fresh) < 0);
    p = pane_open(5,5,0,0);
    assert(p);
    pane_close(p);
    return 0;
}
