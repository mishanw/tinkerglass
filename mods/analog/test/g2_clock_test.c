// SPDX-License-Identifier: AGPL-3.0-or-later
/* A clean signal after the flywheel acquired the other standard's clock. */
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../view/fm_cvbs_demod.h"
#include "../view/pigeon_stream.h"

static fm_cvbs_demod_t decoder;

int main(int argc, char **argv) {
    assert(argc == 3);
    const int pal = !strcmp(argv[1], "pal");
    const int disturb = !strcmp(argv[2], "disturb");
    const int no_vertical = !strcmp(argv[2], "no-vertical");
    const int gap = no_vertical || !strcmp(argv[2], "gap");
    fm_cvbs_init(&decoder, PIGEON_RATE, 1);
    decoder.recover_line_period = 1;
    decoder.despike = CVBS_CLICK_IMPULSES;
    decoder.steady_black = 1;
    int8_t samples[2560];
    uint8_t phase[sizeof samples], accumulator = 0;
    unsigned repaired_before = 0, locked = 0;
    unsigned waiting = 0;
    static uint8_t retained[sizeof decoder.out_y];
    for (unsigned chunk = 0; chunk < 1500; ++chunk) {
        assert(fread(samples, 1, sizeof samples, stdin) == sizeof samples);
        if (chunk == 900) {
            assert(decoder.hsync_locked && decoder.v_locked);
            repaired_before = decoder.line_period_corrections;
            if (disturb) {
                decoder.p_est = PIGEON_RATE / (pal ? 15734.2657f : 15625.0f);
                decoder.h_lines = 0;
                decoder.v_locked = decoder.v_have = 0;
            }
        }
        /* Omit 20 ms without notifying the decoder, like an unmarked
         * discontinuity in pre-decode FM. The clean file supplies the truth. */
        if (gap && chunk >= 900 && chunk < 1020) continue;
        accumulator = pigeon_phase(accumulator, samples, phase, sizeof phase);
        fm_cvbs_process_phase8(&decoder, phase, sizeof phase);
        if (decoder.v_anchor_lines) {
            assert(!decoder.v_locked);
            if (!waiting) memcpy(retained, decoder.out_y, sizeof retained);
            else assert(!memcmp(retained, decoder.out_y, sizeof retained));
            ++waiting;
        }
        if (chunk > 900) locked += !!decoder.v_locked;
    }
    assert(getchar() == EOF && !ferror(stdin));
    if (no_vertical) {
        assert(waiting > 0 && waiting <= 101);
        assert(!decoder.v_anchor_lines && !decoder.v_locked && !decoder.field_reanchors);
        assert(memcmp(retained, decoder.out_y, sizeof retained));
        return 0;
    }
    assert(decoder.v_locked && decoder.color_locked);
    if (gap) {
        assert(pal ? waiting == 0 : (waiting > 0 && waiting <= 101));
        assert(decoder.field_reanchors == (unsigned)!pal);
        if (!pal) assert(locked >= 210);
    } else {
        assert(decoder.field_reanchors == 0 && locked >= 400);
    }
    assert(decoder.line_period_corrections == repaired_before + disturb);
    assert((decoder.detected_std == CVBS_STD_PAL) == pal);
}
