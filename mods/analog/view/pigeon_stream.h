// SPDX-License-Identifier: AGPL-3.0-or-later
/* The Goggles 2 (Pigeon) sample stream, the parts that need no hardware (test/pigeon_test.c).
 *
 * The Pigeon die sends the discriminator's output, not phases: one signed byte a sample, the step of the carrier's phase since
 * the sample before, 127 for half a turn, at 15.36 MS/s, with no framing at all (LAP87/OpenDJI, MIT: sdr/pigeon_iq_tx.c,
 * sdr/pigeon_sdr_daemon.c). The decoder takes phases in 1/256 turn and takes their difference itself (fm_cvbs_process_phase8),
 * so the steps are summed up here: its difference is then the die's byte again, exactly. The die's unit is 127 to half a turn
 * against 128, 0.8 %, which the decoder's level tracking absorbs. */
#ifndef ANALOG_PIGEON_STREAM_H
#define ANALOG_PIGEON_STREAM_H
#include <stdint.h>
#if defined(__aarch64__) && defined(TG_PIGEON_PHASE_NEON)
#include <arm_neon.h>
#endif

#define PIGEON_RATE   15360000u
#define PIGEON_STAGE TG_PATH_PIGEON_STAGE

/* OpenDJI's Band 4 table. Zero is never a valid request. */
static inline int pigeon_nf(int mhz) {
    return mhz >= 5470 && mhz <= 5969 ? 2284 + (mhz - 5470) : 0;
}
#define PIGEON_GAP_US 20000      /* this late, samples are missing; the die sends in batches 6 ms apart */

/* n steps to phases; `at` is the phase before the first. The last phase, for the next call. */
static inline uint8_t pigeon_phase(uint8_t at, const int8_t *step, uint8_t *ph, unsigned n)
{
#if defined(__aarch64__) && defined(TG_PIGEON_PHASE_NEON)
    const uint8x16_t zero = vdupq_n_u8(0);
    uint8x16_t carry = vdupq_n_u8(at);
    while (n >= 16) {
        uint8x16_t x = vld1q_u8((const uint8_t *)step);
        x = vaddq_u8(x, vextq_u8(zero, x, 15));
        x = vaddq_u8(x, vextq_u8(zero, x, 14));
        x = vaddq_u8(x, vextq_u8(zero, x, 12));
        x = vaddq_u8(x, vextq_u8(zero, x, 8));
        x = vaddq_u8(x, carry);
        vst1q_u8(ph, x);
        carry = vdupq_laneq_u8(x,15);
        n -= 16; step += 16; ph += 16;
    }
    at = vgetq_lane_u8(carry,0);
    for (unsigned i=0; i<n; i++) ph[i] = at = (uint8_t)(at + step[i]);
    return at;
#else
    for (unsigned i = 0; i < n; i++) ph[i] = at = (uint8_t)(at + (uint8_t)step[i]);
    return at;
#endif
}

/* The stream carries no count of its samples, so what is missing can only be told by the clock: `samples` of them should have
 * arrived by t0 + samples / rate. */
typedef struct { int64_t t0; uint64_t samples; int have; } pigeon_clock_t;

/* n samples have arrived at now_us. How many are missing before them (0: none). */
static inline uint32_t pigeon_missing(pigeon_clock_t *c, uint64_t now_us, unsigned n)
{
    const int64_t now = (int64_t)now_us;
    if (!c->have) {
        c->have = 1; c->samples = n;
        c->t0 = now - (int64_t)((uint64_t)n * 1000000u / PIGEON_RATE);
        return 0;
    }
    const int64_t late = now - (c->t0 + (int64_t)((c->samples + n) * 1000000u / PIGEON_RATE));
    uint32_t lost = 0;
    if (late > PIGEON_GAP_US) {
        const uint64_t l = (uint64_t)late * (PIGEON_RATE / 1000u) / 1000u;
        lost = l > PIGEON_RATE ? PIGEON_RATE : (uint32_t)l;
        if (l > PIGEON_RATE) c->t0 = now - (int64_t)((c->samples + lost + n) * 1000000u / PIGEON_RATE);     /* a long silence */
    } else if (late < 0) c->t0 += late;          /* the earliest arrivals say when the samples left */
    else c->t0 += late / 256;                    /* and the two clocks may drift apart */
    c->samples += (uint64_t)lost + n;
    return lost;
}

#endif
