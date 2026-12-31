#!/usr/bin/env bash
# g2_bench_diag.sh — Comprehensive G2 analog bench diagnostics.
# Run from the Mac with the goggles on ADB.
# Usage: ./scripts/g2_bench_diag.sh [--serial SERIAL]
# SPDX-License-Identifier: AGPL-3.0-or-later
set -uo pipefail
export ADB_LIBUSB=1

SERIAL="${TG_SERIAL:-987654321ABCDEF}"
while [ $# -gt 0 ]; do
    case "$1" in
        --serial) SERIAL="$2"; shift 2 ;;
        *) echo "Usage: $0 [--serial SERIAL]" >&2; exit 1 ;;
    esac
done

adb_sh() { adb -s "$SERIAL" shell "$@"; }

echo "=== G2 Bench Diagnostic $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="

echo ""
echo "--- 1. Device identity ---"
adb_sh 'getprop ro.product.device; getprop ro.build.display.id; cat /proc/version | head -1' 2>&1

echo ""
echo "--- 2. SELinux ---"
adb_sh 'cat /sys/fs/selinux/enforce; getenforce' 2>&1

echo ""
echo "--- 3. Pigeon die USB ---"
adb_sh '
  for d in /sys/bus/usb/devices/*/; do
    vid=$(cat "$d/idVendor" 2>/dev/null)
    pid=$(cat "$d/idProduct" 2>/dev/null)
    [ -z "$vid" ] && continue
    echo "$d: vid=$vid pid=$pid"
  done
' 2>&1

echo ""
echo "--- 4. TinkerGlass deployment ---"
adb_sh '
  echo "tgd running: $(pidof tgd)"
  echo "analog_view running: $(ps -A | grep analog_view | grep -v grep | awk "{print \$1}")"
  ls -la /data/tinkerglass/mods/analog/ 2>/dev/null | head -5
  echo "mod index:"
  cat /data/tinkerglass/index 2>/dev/null | head -20
' 2>&1

echo ""
echo "--- 5. Pigeon staging (tmpfs) ---"
adb_sh '
  mount | grep tinkerglass/pigeon
  ls -la /data/tinkerglass/pigeon/ 2>/dev/null
  echo "receiver.sha256:"
  cat /data/tinkerglass/pigeon/receiver.sha256 2>/dev/null | head -3
' 2>&1

echo ""
echo "--- 6. Pigeon die processes ---"
adb_sh '
  if [ -x /data/tinkerglass/pigeon/pigeon_adb ]; then
    /data/tinkerglass/pigeon/pigeon_adb -c "ps -A" 2>/dev/null | grep -E "pigeon_iq|iq_tx|sdrs" | head -5
    echo "pigeon_nf on die:"
    /data/tinkerglass/pigeon/pigeon_adb -c "cat /tmp/pigeon_nf 2>/dev/null" 2>/dev/null
    echo "iq_tx log:"
    /data/tinkerglass/pigeon/pigeon_adb -c "cat /tmp/iq_tx.log 2>/dev/null | tail -10" 2>/dev/null
  else
    echo "pigeon_adb not staged"
  fi
' 2>&1

echo ""
echo "--- 7. Pigeon mailbox state ---"
adb_sh '
  if ! command -v busybox >/dev/null 2>&1; then
    echo "busybox not found on host"
    exit 0
  fi
  MB=0x0F800000
  mb1=$(busybox devmem $((MB + 1*4)) 32 2>/dev/null) || { echo "devmem failed (need root)"; exit 0; }
  echo "mb[1] magic = $mb1 (expect 0x50494732)"
  echo "mb[2] cmd   = $(busybox devmem $((MB + 2*4)) 32 2>/dev/null)"
  echo "mb[3] param = $(busybox devmem $((MB + 3*4)) 32 2>/dev/null)"
  echo "mb[4] param = $(busybox devmem $((MB + 4*4)) 32 2>/dev/null)"
  echo "mb[5] faults= $(busybox devmem $((MB + 5*4)) 32 2>/dev/null)"
  echo "mb[8] seq   = $(busybox devmem $((MB + 8*4)) 32 2>/dev/null)"
  echo "mb[9] nf    = $(busybox devmem $((MB + 9*4)) 32 2>/dev/null)"
  echo "mb[10] sh   = $(busybox devmem $((MB + 10*4)) 32 2>/dev/null)"
  echo "mb[11] pk   = $(busybox devmem $((MB + 11*4)) 32 2>/dev/null)"
  echo "mb[12]      = $(busybox devmem $((MB + 12*4)) 32 2>/dev/null)"
  echo "mb[13] cfg  = $(busybox devmem $((MB + 13*4)) 32 2>/dev/null)"
  echo "mb[18] ant  = $(busybox devmem $((MB + 18*4)) 32 2>/dev/null)"
  echo "mb[19] gain = $(busybox devmem $((MB + 19*4)) 32 2>/dev/null)"
  echo "mb[20]      = $(busybox devmem $((MB + 20*4)) 32 2>/dev/null)"
  echo "mb[25] budg = $(busybox devmem $((MB + 25*4)) 32 2>/dev/null)"
  echo "mb[26] fsh  = $(busybox devmem $((MB + 26*4)) 32 2>/dev/null)"
  echo "mb[27] fsent= $(busybox devmem $((MB + 27*4)) 32 2>/dev/null)"
' 2>&1

echo ""
echo "--- 8. Analog service status ---"
adb_sh '
  echo "status:"
  cat /data/tinkerglass/data/analog/analog.status 2>/dev/null
  echo ""
  echo "pigeon_nf.ready:"
  cat /data/tinkerglass/pigeon/pigeon_nf.ready 2>/dev/null
  echo ""
  echo "service log (last 15):"
  tail -15 /data/tinkerglass/run/analog/service.log 2>/dev/null
' 2>&1

echo ""
echo "--- 9. Display state ---"
adb_sh '
  echo "gui_hide lease:"
  cat /data/tinkerglass/run/display/gui_hide 2>/dev/null || echo "none"
  echo "gui_hidden:"
  cat /data/tinkerglass/run/display/gui_hidden 2>/dev/null || echo "none"
  echo ""
  echo "dri summary (planes):"
  cat /sys/kernel/debug/dri/0/summary 2>/dev/null | head -20
  echo ""
  echo "dmesg display (last 10):"
  dmesg | grep -iE "vop|plane|display|frame" | tail -10
' 2>&1

echo ""
echo "--- 10. TG log (last 15) ---"
adb_sh 'tail -15 /data/tinkerglass/log/tinkerglass.log 2>/dev/null' 2>&1

echo ""
echo "--- 11. Mailbox live stream check (5s) ---"
adb_sh '
  MB=0x0F800000
  seq1=$(busybox devmem $((MB + 8*4)) 32 2>/dev/null)
  pk1=$(busybox devmem $((MB + 11*4)) 32 2>/dev/null)
  nf1=$(busybox devmem $((MB + 9*4)) 32 2>/dev/null)
  sleep 5
  seq2=$(busybox devmem $((MB + 8*4)) 32 2>/dev/null)
  pk2=$(busybox devmem $((MB + 11*4)) 32 2>/dev/null)
  nf2=$(busybox devmem $((MB + 9*4)) 32 2>/dev/null)
  echo "5s delta: seq $seq1 -> $seq2, pk $pk1 -> $pk2, nf $nf1 -> $nf2"
  if [ "$seq1" = "$seq2" ]; then
    echo "WARNING: sequence not advancing — hook may not be active"
  else
    echo "Stream is active"
  fi
' 2>&1

echo ""
echo "--- 12. RTOS context probe ---"
adb_sh '
  MB=0x0F800000
  MB_CMD=$((MB + 2*4))
  MB3=$((MB + 3*4))
  MB4=$((MB + 4*4))
  peek32() {
    busybox devmem $MB3 32 $1 2>/dev/null
    busybox devmem $MB4 32 1 2>/dev/null
    busybox devmem $MB_CMD 32 1 2>/dev/null
    local i=0
    while [ $i -lt 20 ]; do
      cmd=$(busybox devmem $MB_CMD 32 2>/dev/null)
      [ "$cmd" = "0x00000000" ] && break
      sleep 0.1; i=$((i+1))
    done
    busybox devmem 0x0F580000 32 2>/dev/null
  }
  ctx=$(peek32 0x101D6A74)
  echo "RTOS AMT RX context ptr = $ctx"
  if [ -n "$ctx" ] && [ "$ctx" != "0x00000000" ]; then
    cfg_addr=$(printf "0x%X" $(($ctx + 0x20F1C)))
    cfg0=$(peek32 "$cfg_addr")
    echo "cfg0 at $cfg_addr = $cfg0"
  fi
' 2>&1

echo ""
echo "=== Diagnostic complete ==="
