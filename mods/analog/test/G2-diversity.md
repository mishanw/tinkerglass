# G2 receiver comparison

**Recommendation** — Keep the single-stream receiver as the live reference. Test synchronized IQ combining ahead of the FM discriminator as a separate receiver option. Compare sending the combined FM stream with sending decoded rows on the same hardware before choosing where to decode video.

This experiment starts at `5f1ba4aa`, the G2 revision reported to have shown a live but unstable picture. The two follow-up receiver builds are untested on goggles. Neither enables extra physical antennas.

## Receiver changes

- `721431e5` separates the sample clock from USB arrival time. The first-light receiver inferred losses whenever delivery fell behind 15.36 million samples per second. The new clock records idle time and skips known discards once. Without sequence numbers, silent upstream loss remains unknown.
- `a37d4231` also preserves FM steps. Multiplying discriminator output cannot increase RF gain. In the previous automatic startup path a step of −40 multiplied by 1,442 and narrowed to signed 16 bits before shifting could become +30. The G2 quick bar now reports line sync and the viewer avoids claims of measured RF strength or four-antenna reception.
- [Diversity adapter](../pigeon/diversity.h) and [comparison](g2_diversity.c) exercise TinkerGlass MRC before the PRW1 row encoder. They run offline. The production USB stream has a single signed frequency step per sample, with no per-antenna complex samples or power measurements.

## Reproduce

From the repository root on macOS or Linux with Python 3 and a C compiler, run

```sh
python3 -I mods/analog/test/g2_compare.py
```

With the host development dependencies installed, run

```sh
node --import tsx --test --import=./host/leftovers.ts mods/analog/test/g2.test.ts mods/analog/test/g2_rows.test.ts
```

The [pacing check](g2_pacing.c) sends the same generated 3,840,000 samples in 92,160-byte bursts every 6, 23.04 and 31 ms. At 23.04 ms, with software gain isolated at unity, the old clock reported 41 artificial gaps and 14,299,504 missing samples. NTSC field completions rose from 7 to 14 and PAL from 4 to 12 with the new clock. These are per input clip, not wall-clock frame rates.

## What the simulation predicts

Each of two standards uses five scenes and three deterministic noise seeds. Each 250 ms clip supplies one, two and four lanes from the same synthetic capture. The test uses a stationary color chart, fixed phase offsets and independent additive noise. In the rotating fade one receiver drops to amplitude 2 from 48 every 15 ms. In the shared fade all inputs drop together for 15 ms out of every 60 ms. These amplitudes are arbitrary digital units.

NTSC results below sum complete PRW1 fields over three clips. Line sync is the fraction of decoder lines with an on-time sync pulse. Luma error is the mean absolute difference in 8-bit luma from a clean decode of the same stationary chart, excluding the first and last 12 rows and missing fields. Lower is better. Missing fields are reported separately because badly damaged fields can disappear from the error metric.

| Scene | Inputs | Complete fields | On-time sync | Luma error |
|---|---:|---:|---:|---:|
| Weak | 1 | 33 | 95.57% | 23.12 |
| Weak | 2 | 33 | 98.53% | 21.61 |
| Weak | 4 | 36 | 98.65% | 15.03 |
| Rotating fade | 1 | 33 | 71.26% | 39.98 |
| Rotating fade | 2 | 34 | 97.08% | 17.33 |
| Rotating fade | 4 | 36 | 98.65% | 10.40 |
| Shared fade | 1 | 33 | 71.26% | 39.98 |
| Shared fade | 2 | 33 | 71.28% | 34.85 |
| Shared fade | 4 | 33 | 71.28% | 31.74 |

There are counterexamples. On PAL with shared fades, all three paths delivered zero complete fields. In the equal PAL scene the two-input run completed 19 fields against 24 for both one and four. See [all results](g2_comparison.txt). A higher field count alone is insufficient evidence of picture quality.

### Transport budget

| NTSC payload | Required MB/s | Fraction at 4 MB/s |
|---|---:|---:|
| One FM-S8 stream at 15.36 MS/s | 15.360 | 26.0% |
| 520-pixel PRW1 NV12 plus markers | 11.599 | 34.5% |

This models payload only. The 4 MB/s figure is a reported operating point. It does not establish the maximum USB rate. Sending raw four-lane IQ8 would require 122.88 MB/s before overhead. Combining upstream can preserve the single-stream transport cost. PRW1 reduces traffic but needs a sustained source and enough radio compute. Neither path reaches full cadence at 4 MB/s.

## Hardware decision

The [HaloOS guide](https://halo.racecopter.io/analog.html) describes four-antenna combining and radio-side row decoding. The [public source](https://github.com/shambler123/HaloOS-Core/tree/19090aade4eb398b41044f349bf59669f7816fce) omits the analog radio image. This comparison uses TinkerGlass code and generated inputs. It does not execute HaloOS, validate any antenna mask or measure RF sensitivity, flight distance, latency or display quality.

First verify the two single-stream revisions on the same channel with the same camera and report input rate, discarded blocks, on-time lines, visible field continuity and loss recovery. Next establish which IQ lanes are simultaneous, fresh and independently responsive before considering live combining. The replay tool accepts interleaved signed IQ8 in I0 Q0 through I3 Q3 order in explicit `iq8x4` mode. It rejects constant or duplicated blocks, which cannot by itself prove antenna independence. Use complete 3,840-sample blocks. Compare identical fades with controlled attenuation and measure camera-to-panel time separately.
