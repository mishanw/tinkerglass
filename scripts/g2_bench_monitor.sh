#!/usr/bin/env bash
# g2_bench_monitor.sh — Live Pigeon mailbox monitor for G2 analog bench.
# Run from the Mac WHILE VTX is on. Prints radio state every 2 seconds.
# Shows: seq (advancing=streaming), nf (should match target), pk (signal level),
#        sh (shift tier), and cfg0 result.
# CTRL-C to stop.
# SPDX-License-Identifier: AGPL-3.0-or-later
set -uo pipefail
export ADB_LIBUSB=1

SERIAL="${TG_SERIAL:-987654321ABCDEF}"
INTERVAL="${1:-2}"

adb_sh() { adb -s "$SERIAL" shell "$@" 2>/dev/null; }

echo "=== G2 Bench Live Monitor (every ${INTERVAL}s) ==="
echo "seq=halves written  nf=tuned freq  pk=peak signal  sh=shift tier  budget=call limit"
echo "Press CTRL-C to stop. Turn VTX on and watch for pk to rise."
echo ""

MB_BASE="0x0F800000"
# mb[8]=seq  mb[9]=nf  mb[10]=sh  mb[11]=pk  mb[13]=cfg_result  mb[25]=budget
prev_seq=""
while true; do
    ts=$(date +%H:%M:%S)
    raw=$(adb_sh "
      seq=\$(busybox devmem $((0x0F800000 + 8 * 4)) 32) || seq=ERR
      nf=\$(busybox devmem $((0x0F800000 + 9 * 4)) 32) || nf=ERR
      sh=\$(busybox devmem $((0x0F800000 + 10 * 4)) 32) || sh=ERR
      pk=\$(busybox devmem $((0x0F800000 + 11 * 4)) 32) || pk=ERR
      cfg=\$(busybox devmem $((0x0F800000 + 13 * 4)) 32) || cfg=ERR
      bgt=\$(busybox devmem $((0x0F800000 + 25 * 4)) 32) || bgt=ERR
      echo seq=\$seq nf=\$nf sh=\$sh pk=\$pk cfg=\$cfg budget=\$bgt
    " | tr -d '\r') || raw="read failed"

    # Parse out the values for annotation
    nf_hex=$(echo "$raw" | grep -o 'nf=0x[0-9A-Fa-f]*' | cut -d= -f2)
    pk_hex=$(echo "$raw" | grep -o 'pk=0x[0-9A-Fa-f]*' | cut -d= -f2)
    seq_hex=$(echo "$raw" | grep -o 'seq=0x[0-9A-Fa-f]*' | cut -d= -f2)

    # Convert NF to MHz for readability
    nf_note=""
    if [ -n "$nf_hex" ] && [ "$nf_hex" != "ERR" ]; then
        nf_dec=$((nf_hex))
        if [ "$nf_dec" -ge 2284 ] && [ "$nf_dec" -le 2783 ]; then
            freq_mhz=$((5470 + nf_dec - 2284))
            nf_note=" (${freq_mhz}MHz)"
        fi
    fi

    # Annotate peak: 0=no signal, >0=receiving
    pk_note=""
    if [ -n "$pk_hex" ] && [ "$pk_hex" != "ERR" ]; then
        pk_dec=$((pk_hex))
        if [ "$pk_dec" -eq 0 ]; then
            pk_note=" [NO SIG]"
        elif [ "$pk_dec" -lt 10 ]; then
            pk_note=" [WEAK]"
        elif [ "$pk_dec" -lt 50 ]; then
            pk_note=" [MODERATE]"
        else
            pk_note=" [STRONG]"
        fi
    fi

    # Check if seq is advancing
    seq_note=""
    if [ -n "$seq_hex" ] && [ -n "$prev_seq" ] && [ "$seq_hex" = "$prev_seq" ]; then
        seq_note=" [STALLED]"
    fi
    prev_seq="$seq_hex"

    echo "[$ts] $raw$nf_note$pk_note$seq_note"
    sleep "$INTERVAL"
done
