// SPDX-License-Identifier: AGPL-3.0-or-later
#include "../bridge/net_ask.c"
#include "../bridge/liveview.c"
#include <assert.h>

struct mdc_api mdc;
int mdc_load(char *why, size_t n) { (void)why; (void)n; return -1; }
void vlog(const char *fmt, ...) { (void)fmt; }
uint64_t now_us(void) { return 1234; }
static unsigned char frame[] = {0,0,0,1,0x65,0,0,0,1,0x67};
static int sb(void *buf, void **out) { *out = buf; return 0; }
static int map(uint64_t handle, void **out) { (void)handle; *out = frame; return 0; }
static int unmap(uint64_t handle) { (void)handle; return 0; }
int main(int argc, char **argv) {
    assert(argc == 2);
    volatile sig_atomic_t stop = 0;
    net_link_t link;
    int up = net_current(&stop, &link);
    assert(up == atoi(argv[1]));
    if (!up) return 0;
    assert(!strcmp(link.holder, "91:53") && !strcmp(link.ip, "192.0.2.1"));
    mdc.buffer_get_sb = sb;
    mdc.mem_map = map;
    mdc.mem_unmap = unmap;
    uint8_t buf[128] = {0};
    g_open = 1;
    buf[SB_PAYLOAD_LEN] = 5;
    on_buffer(NULL, buf, 0, NULL);
    assert(!g_count);
    buf[SB_EXTRA_LEN] = buf[SB_EXTRA_OFF] = 5;
    on_buffer(NULL, buf, 0, NULL);
    au_t au;
    assert(liveview_next(&au, 0) == 1 && au.n == 10 && au.key);
    assert(!memcmp(au.data, frame+5, 5) && !memcmp(au.data+5, frame, 5));
    free(au.data);
    liveview_restart();
    buf[SB_EXTRA_LEN] = 0;
    on_buffer(NULL, buf, 0, NULL);
    assert(!g_count);
    liveview_close();
    return 0;
}
