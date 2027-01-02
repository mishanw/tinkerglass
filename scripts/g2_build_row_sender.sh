#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Optional offline build. Keep the raw sender and upstream checkout intact.
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:-out/g2-bench/rows}
sdr=${OPENDJI_SDR:-../sources/repos/opendji/sdr}
if [[ ! -f "$sdr/pigeon_iq_tx.c" || ! -f "$sdr/fm_s8_ap.h" ]]; then
    echo 'Set OPENDJI_SDR to the OpenDJI sdr directory.' >&2
    exit 2
fi
mkdir -p "$out"
work=$(mktemp -d "$out/.row-build.XXXXXX")
trap 'rm -f "$work/sender"; rmdir "$work"' EXIT
src=mods/analog
flags=(-O3 -mcpu=cortex-a7 -marm -mfloat-abi=softfp -mfpu=neon-vfpv4
       -ffp-contract=off -fno-math-errno -ffreestanding -fno-builtin -ffunction-sections
       -fdata-sections -DCVBS_ROW_SINK -DTG_RECEIVER_LAYOUT=2 -DCVBS_OUT_YUV)
python3 -I - "$sdr/pigeon_iq_tx.c" <<'PY' |
from pathlib import Path
import sys
s = Path(sys.argv[1]).read_text()
def change(old, new, count=1):
    global s
    if s.count(old) != count:
        sys.exit("OpenDJI batch writer changed. Review the adapter before building.")
    s = s.replace(old, new)
change('g_usb_stack[16384]', 'g_usb_stack[65536]')
marker = 'static __attribute__((used, noreturn)) void usb_writer_entry(void)'
change(marker, '#include "sender_adapter.h"\n' + marker)
change('write_all_usb(g_usb_fd,', 'row_batch(g_usb_fd,')
change('write_all_usb(ufd,', 'row_batch(ufd,')
# Match the normal FM path inside c_main. Recent versions also initialize
# a phase table in a separate writer that cannot feed this row decoder.
entry = 'int c_main(int argc, char **argv) {'
if s.count(entry) != 1:
    sys.exit('Unrecognized OpenDJI entry point.')
prefix, main = s.split(entry)
init = '    pr_sender_init(&row_tx, 0, row_write, &row_output);'
if 'int raw_mode' in main:
    dispatch = '    if (kmod_mode) return run_kmod_mode(sync_usb);'
    if main.count(dispatch) != 1 or main.count('    if (!raw_mode) init_phase_lut();') != 1:
        sys.exit('Unrecognized OpenDJI output modes.')
    main = main.replace(dispatch, '    if (is_7m || raw_mode || kmod_mode) return 2;\n' + init)
elif main.count('    init_phase_lut();') == 1 and 'kmod_mode' not in main:
    main = main.replace('    init_phase_lut();', '    if (is_7m) return 2;\n' + init + '\n    init_phase_lut();')
else:
    sys.exit('Unrecognized OpenDJI FM sender.')
s = prefix + entry + main
print(s)
PY
arm-none-eabi-gcc "${flags[@]}" -I"$sdr" -I"$src/pigeon" -nostdlib -static \
    -Wl,--gc-sections,--build-id=none,-Ttext-segment=0x10000,-z,noexecstack,-e,_start -x c - "$src/pigeon/sender.c" \
    "$src/pigeon/encoder.c" "$src/view/fm_cvbs_demod.c" -lm -lc -lgcc -o "$work/sender"
arm-none-eabi-size "$work/sender"
undefined=$(arm-none-eabi-nm -u "$work/sender")
test -z "$undefined"
symbols=$(arm-none-eabi-nm --defined-only "$work/sender")
for name in _start pr_sender_init pr_send pr_feed; do
    grep -q " T $name$" <<< "$symbols" || { echo "Missing $name" >&2; exit 1; }
done
mv -f "$work/sender" "$out/pigeon_iq_tx_rows"
