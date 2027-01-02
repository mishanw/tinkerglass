# G2 FM-S8 field sync bench, R1 (5658 MHz)

The host field decoder at `03ca0867` recovered a recognizable camera image and OSD on CP-A. Displaced bands returned near the end of the 18-field offline replay. CP-B produced zero vertically locked rows. CP-A is the baseline for the next capture. These measurements apply to this branch's FM-S8 path. LAP87's [analog PR #109](https://github.com/tinkerglass-org/tinkerglass-mod-analog/pull/109) uses a different receive path.

| Raw FM | Samples | On-time lines | Vertically locked active rows |
| --- | ---: | ---: | ---: |
| Run A, CP-A `4da73dc354d7` | 4,746,291 | 3,568 / 4,856 | 1,603 |
| Run B, CP-B `3c95db85573f` | 5,088,254 | 23 / 5,093 | 0 |
| Transmitter off | 6,693,780 | 35 / 6,617 | 0 |

The CP identifiers are hash prefixes in the run manifests. The manifests and service logs disagree on the viewer install revision, so the running viewer still needs a binary readback.

All three recordings ended early. At 15.36 MS/s the A and B files contain 0.309 s and 0.331 s of samples. Their last receive times preceded the approximate transmitter-on markers by 13 s and 36 s, respectively. The raw files alone cannot establish a power-matched A/B comparison. The longer B service trace also showed no vertical lock across 93 snapshots.

Run C contains telemetry only. Across 244.0 s the decoder reanchored 722 times (2.96/s). In the longest uninterrupted interval where at least half of lines arrived on time, it reanchored 715 times in 107.2 s (6.67/s). Vertical lock appeared in 38 of the 108 snapshots and color lock in 70. The reported 3–4% noise measures large FM phase steps. The observations leave both RF impairment and sample loss open.

## Offline changes tested

| Change from baseline | On-time lines on A | Other observation |
| --- | ---: | --- |
| Baseline | 73.5% | 73 misplaced rows on the synthetic NTSC gap fixture |
| Slicer hysteresis of ±2% of the tracked envelope while horizontally locked | 18.0% | Zero vertically locked active rows |
| Same hysteresis at ±4% | 58.4% | 1,363 vertically locked active rows |
| Double the votes required for horizontal phase reacquisition during vertical lock | 64.1% | 180 misplaced rows on the same fixture |
| Inhibit phase reacquisition for two fields after vertical lock | 73.5% | Matched baseline on A and the gap fixture |

The short A replay completed zero field reanchors. It exposes line-timing regressions but cannot validate a fix for the frequent reanchoring in C. The decoder defaults remain at the baseline. [All 30 replay measurements](g2-sync-comparison.csv)

## Replaying a capture

From the repository root, run the following on a signed FM-S8 segment. The renderer writes NTSC fields as planar 640 × 240 YUV 4:2:2 and reports the ending sample offset, vertical-lock flag and color-lock flag for each emitted field. Play the result at field cadence to inspect row displacement. Timing here counts samples inside one segment.

```sh
cc -O3 -std=gnu11 -ffp-contract=off -DCVBS_OUT_YUV -Imods/analog/view \
  mods/analog/test/g2_render_fields.c mods/analog/view/fm_cvbs_demod.c -lm -o /tmp/g2-render-fields
/tmp/g2-render-fields < segment.s8 > fields.yuv 2> fields.csv
```

For the next bench, use the same viewer and CP-A. Point the [host recorder](../scripts/g2_record_segments.py) at the existing forwarded FM mirror with `python3 scripts/g2_record_segments.py PORT NEW_DIRECTORY --seconds 45`. It saves one waveform per connection and writes host UTC and monotonic timestamps to `receive.jsonl`. Verify with the transmitter off that bytes resume after an EOF. Then record one ten-second on window, its actual on/off times, service counters and an eyepiece clip. Replay each segment separately. A waveform spanning a visible jump and its corresponding telemetry is the missing evidence.
