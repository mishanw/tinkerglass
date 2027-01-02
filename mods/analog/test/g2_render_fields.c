// SPDX-License-Identifier: AGPL-3.0-or-later
/* Render decoded NTSC fields from bench FM-S8, without the display scaler. */
#include <inttypes.h>
#include <stdio.h>
#include "fm_cvbs_demod.h"
#include "pigeon_stream.h"
#include "pigeon_repeat.h"

int main(void) {
    static fm_cvbs_demod_t d;
    static pigeon_history_t history;
    fm_cvbs_init(&d, PIGEON_RATE, 1);
    d.recover_line_period = 1;
    d.despike = CVBS_CLICK_IMPULSES;
    d.steady_black = 1;
    uint8_t phase[5120], last = 0;
    int8_t fm[sizeof phase];
    size_t n;
    uint32_t skipped = 0;
    uint64_t start = 0;
    while ((n = fread(fm, 1, sizeof fm, stdin))) {
        if (pigeon_repeated(&history, fm, (uint32_t)n)) {
            skipped += (uint32_t)n;
            start += n;
            continue;
        }
        if (skipped) fm_cvbs_skip(&d, skipped);
        skipped = 0;
        last = pigeon_phase(last, fm, phase, (uint32_t)n);
        for (size_t i = 0; i < n; i += 256) {
            uint32_t len = n-i < 256 ? (uint32_t)(n-i) : 256;
            uint32_t origin = d.field_reanchors;
            if (!fm_cvbs_process_phase8(&d, phase+i, len) || origin != d.field_reanchors) continue;
            if (d.out_h != 240) return 2;
            fprintf(stderr, "%" PRIu64 ",%d,%d\n", start+i+len, d.v_locked, d.color_locked);
            if (fwrite(d.out_y, sizeof d.out_y[0], 240, stdout) != 240) return 3;
            for (int j=0;j<2;j++)
                if (fwrite(d.out_c[j], sizeof d.out_c[j][0], 240, stdout) != 240) return 3;
        }
        start += n;
    }
    return ferror(stdin) || fflush(stdout);
}
