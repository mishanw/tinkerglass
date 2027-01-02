// SPDX-License-Identifier: AGPL-3.0-or-later
// Read Network 0.3.x state without starting Wi-Fi. Refuse absent or stale links.
#include <net/if.h>
#include "tg_contract.h"
#include "tg_status.h"

typedef struct { long pid; unsigned long long start; char iface[IFNAMSIZ]; } g2_link;
static int get_link(g2_link *link) {
    char path[512], text[2048];
    const char *root = getenv("TG_RUN_ROOT");
    if (!root || !*root) root = TG_PATH_RUN;
    if (snprintf(path, sizeof path, "%s/" TG_NETWORK_MOD "/network.state", root) >= (int)sizeof path ||
        tg_status_read(path, text, sizeof text) < 0 || strncmp(text, "state=up\n", 9)) return 0;
    tg_status s;
    tg_status_parse(text, &s);
    if (s.pid <= 1 || !s.start || !tg_status_writer_alive(&s)) return 0;
    const char *p = strstr(text, "\ninterface=");
    if (!p) return 0;
    p += 11;
    size_t n = strcspn(p, "\r\n");
    if (!n || n >= sizeof link->iface) return 0;
    *link = (g2_link){.pid=s.pid, .start=s.start};
    memcpy(link->iface, p, n);
    return 1;
}
