// SPDX-License-Identifier: AGPL-3.0-or-later
#ifndef PANE_H
#define PANE_H
#include <stdint.h>
typedef struct pane pane_t;
pane_t *pane_open(int w, int h, int x, int y);
int pane_show(pane_t *p, const uint32_t *px, int stride);
int pane_move(pane_t *p, int x, int y);
void pane_close(pane_t *p);
#endif
