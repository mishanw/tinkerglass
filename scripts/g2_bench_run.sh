#!/usr/bin/env bash
# g2_bench_run.sh — Full G2 analog bench automation.
# Run from the Mac. Handles: ADB check → deploy → pigeon stage → start tgd →
# activate analog → continuous monitoring. Reports diagnostics at each step.
# CTRL-C to stop. VTX should be turned on when prompted.
# SPDX-License-Identifier: AGPL-3.0-or-later
set -uo pipefail
export ADB_LIBUSB=1

SERIAL="${TG_SERIAL:-987654321ABCDEF}"
FREQ="${TG_ANALOG_FREQ:-5658}"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
LOG="/tmp/g2_bench_$(date +%Y%m%d_%H%M%S).log"

adb_sh() { adb -s "$SERIAL" shell "$@" 2>/dev/null | tr -d '\r'; }
log() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$LOG"; }
die() { log "FATAL: $*"; exit 1; }

MB() { adb_sh "busybox devmem $((0x0F800000 + $1 * 4)) 32" 2>/dev/null; }

snap_mailbox() {
    local seq nf sh pk cfg bgt magic cmd
    magic=$(MB 1); cmd=$(MB 2); seq=$(MB 8); nf=$(MB 9)
    sh=$(MB 10); pk=$(MB 11); cfg=$(MB 13); bgt=$(MB 25)
    echo "magic=$magic cmd=$cmd seq=$seq nf=$nf sh=$sh pk=$pk cfg=$cfg budget=$bgt"
}

log "=== G2 Bench Run (freq=${FREQ} MHz) ==="
log "Log: $LOG"
echo ""

# Step 1: ADB check
log "[1/6] Checking ADB..."
dev=$(adb -s "$SERIAL" shell getprop ro.product.device 2>/dev/null | tr -d '\r')
[ "$dev" = "e3t_zv900" ] || die "Expected e3t_zv900 but got '$dev'. Wrong device or no ADB."
log "  Device: $dev (G2 confirmed)"

# Step 2: Check TG deployment
log "[2/6] Checking TG deployment..."
tg_ver=$(adb_sh "cat /data/tinkerglass/version 2>/dev/null" || echo "none")
tg_analog=$(adb_sh "ls /data/tinkerglass/bin/analog_view 2>/dev/null && echo exists || echo missing")
log "  TG version: $tg_ver"
log "  analog_view: $tg_analog"
[ "$tg_analog" = "exists" ] || die "analog_view not deployed. Run 'tg dev push' first."

# Step 3: Check Pigeon staging
log "[3/6] Checking Pigeon staging..."
stage_ok=$(adb_sh "[ -d /data/tinkerglass/pigeon ] && [ -f /data/tinkerglass/pigeon/pigeon_iq_tx ] && [ -f /data/tinkerglass/pigeon/pigeon_ondevice.sh ] && echo ok || echo missing")
log "  Staging: $stage_ok"
[ "$stage_ok" = "ok" ] || die "Pigeon not staged. Run g2_pigeon_stage.sh first."

# Step 4: Start tgd
log "[4/6] Starting tgd..."
tgd_pid=$(adb_sh "pidof tgd" || echo "")
if [ -z "$tgd_pid" ]; then
    adb_sh "nohup /data/tinkerglass/bin/tgd > /dev/null 2>&1 &"
    sleep 3
    tgd_pid=$(adb_sh "pidof tgd" || echo "")
    [ -n "$tgd_pid" ] || die "tgd failed to start"
fi
log "  tgd PID: $tgd_pid"

# Step 5: Activate analog
log "[5/6] Activating analog..."
adb_sh "echo 'set-mode analog band R ch 1 freq $FREQ' >> /data/tinkerglass/data/analog/analog.cmd"
sleep 2

# Wait for Pigeon die boot (up to 90s)
log "  Waiting for Pigeon die boot..."
for i in $(seq 1 45); do
    status=$(adb_sh "cat /data/tinkerglass/data/analog/analog.status 2>/dev/null" || echo "")
    if echo "$status" | grep -q 'state=viewing'; then
        log "  Analog state=viewing at ${i}×2s"
        break
    fi
    if [ "$i" = "45" ]; then
        log "  WARNING: state=viewing not reached after 90s"
        log "  Last status: $status"
    fi
    sleep 2
done

# Step 6: Pre-VTX diagnostic snapshot
log "[6/6] Pre-VTX snapshot..."
mb_pre=$(snap_mailbox)
log "  Mailbox: $mb_pre"

svc=$(adb_sh "tail -3 /data/tinkerglass/run/analog/service.log 2>/dev/null" || echo "")
log "  Service log tail: $svc"

procs=$(adb_sh "ps -A | grep -E 'analog_view|pigeon' | grep -v grep" || echo "none")
log "  Procs: $procs"

echo ""
log "============================================="
log "PRE-VTX BASELINE CAPTURED"
log "Turn VTX on R1 ($FREQ MHz) now."
log "Keep it on for at least 2-3 minutes."
log "Monitoring every 2s... CTRL-C to stop."
log "============================================="
echo ""

# Continuous monitoring loop
prev_seq=""
n=0
while true; do
    ts=$(date +%H:%M:%S)
    mb=$(snap_mailbox)

    # Also read service log for demod stats
    trace=$(adb_sh "grep 'g2_trace' /data/tinkerglass/run/analog/service.log 2>/dev/null | tail -1" || echo "")

    # Parse key values
    seq_v=$(echo "$mb" | grep -o 'seq=0x[0-9A-Fa-f]*' | cut -d= -f2)
    pk_v=$(echo "$mb" | grep -o 'pk=0x[0-9A-Fa-f]*' | cut -d= -f2)
    nf_v=$(echo "$mb" | grep -o 'nf=0x[0-9A-Fa-f]*' | cut -d= -f2)

    # Annotate
    nf_note=""
    if [ -n "$nf_v" ] && [ "$nf_v" != "ERR" ]; then
        nf_dec=$((nf_v))
        [ "$nf_dec" -ge 2284 ] && [ "$nf_dec" -le 2783 ] && nf_note=" ($(( 5470 + nf_dec - 2284 ))MHz)"
    fi

    pk_note=""
    if [ -n "$pk_v" ] && [ "$pk_v" != "ERR" ]; then
        pk_dec=$((pk_v))
        if [ "$pk_dec" -eq 0 ]; then pk_note=" [NO SIG]"
        elif [ "$pk_dec" -lt 20 ]; then pk_note=" [NOISE]"
        elif [ "$pk_dec" -lt 100 ]; then pk_note=" [WEAK]"
        elif [ "$pk_dec" -lt 1000 ]; then pk_note=" [MODERATE]"
        elif [ "$pk_dec" -ge 4095 ]; then pk_note=" [SATURATED]"
        else pk_note=" [STRONG]"
        fi
    fi

    seq_note=""
    [ -n "$seq_v" ] && [ -n "$prev_seq" ] && [ "$seq_v" = "$prev_seq" ] && seq_note=" [STALLED]"
    prev_seq="$seq_v"

    # Demod stats from trace
    demod_note=""
    if [ -n "$trace" ]; then
        fields=$(echo "$trace" | grep -o 'fields=[0-9]*' | cut -d= -f2)
        clear=$(echo "$trace" | grep -o 'clear=[0-9]*' | cut -d= -f2)
        noise=$(echo "$trace" | grep -o 'noise_pct=[0-9]*' | cut -d= -f2)
        video=$(echo "$trace" | grep -o 'video=[0-9]' | cut -d= -f2)
        push_err=$(echo "$trace" | grep -o 'push_error_total=[0-9]*' | cut -d= -f2)
        sync_err=$(echo "$trace" | grep -o 'mem_sync_error_total=[0-9]*' | cut -d= -f2)
        demod_note=" | demod: fields=$fields clear=$clear noise=$noise% video=$video pushErr=$push_err syncErr=$sync_err"
    fi

    line="[$ts] $mb$nf_note$pk_note$seq_note$demod_note"
    echo "$line" | tee -a "$LOG"

    n=$((n + 1))
    # Every 15 samples (30s), print a summary line
    if [ $((n % 15)) -eq 0 ]; then
        log "  --- 30s mark: $(echo "$mb" | sed 's/ /  /g') ---"
    fi

    sleep 2
done
