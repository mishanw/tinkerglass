#!/system/bin/sh
# g2_pigeon_ondevice.sh — On-device Pigeon die analog bringup for DJI Goggles 2.
# Runs entirely on the goggles (no Mac). Called by capture_pigeon.c's radio_load()
# or manually from adb shell.
#
# Pre-requisites (staged per boot via g2_pigeon_stage.sh):
#   /data/tinkerglass/pigeon/die_probe          (BootROM USB loader)
#   /data/tinkerglass/pigeon/normal_volatile.img (patched plaintext)
#   /data/tinkerglass/pigeon/cp_volatile.img     (patched plaintext + RTA7 hook)
#   /data/tinkerglass/pigeon/info_volatile.img   (plaintext)
#   /data/tinkerglass/pigeon/pigeon_adb          (die ADB client)
#   /data/tinkerglass/pigeon/pigeon_iq_tx        (IQ ring transmitter)
#
# Safety: volatile LK mode-0 (no modem-pub_key), never touches /system /vendor
# bootloader OTP efuse RPMB. Power cycle = stock. Stage in tmpfs only.
#
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu

STAGE="/data/tinkerglass/pigeon"
BOOTAREA="/vendor/modem_firmware/pigeon/bootarea.img"

# G2 firmware has binaries at /system/bin/bin/ (extra nesting)
if [ -x /system/bin/bin/fastboot ]; then
    FASTBOOT=/system/bin/bin/fastboot
elif [ -x /system/bin/fastboot ]; then
    FASTBOOT=/system/bin/fastboot
else
    FASTBOOT=$(which fastboot 2>/dev/null || echo /system/bin/bin/fastboot)
fi
DIE_PROBE="$STAGE/die_probe"
PIGEON_ADB="$STAGE/pigeon_adb"
PIGEON_IQ="$STAGE/pigeon_iq_tx"
HALVES="${TG_ANALOG_PIGEON_HALVES:-120}"
FREQ="${TG_ANALOG_PIGEON_MHZ:-5658}"

log() { echo "[pigeon] $*"; }

device=$(getprop ro.product.device)
if [ "$device" != "e3t_zv900" ]; then
    log "ERROR: device='$device', expected e3t_zv900. Refusing."
    exit 1
fi

# Both stock and analog enumerate as 5002. Let the stock agent see BootROM
# once, then verify that its firmware has exposed the stock interface.
if [ "${1:-}" = "--restore" ]; then
    if grep -q "^tmpfs $STAGE tmpfs " /proc/mounts; then
        rm -f "$STAGE/pigeon_nf.ready" "$STAGE/pigeon_nf.req"
    fi
    if [ "$(getprop init.svc.dji_sdrs_agent)" = stopped ] &&
       [ "$(cat /sys/bus/usb/devices/2-1:1.6/bInterfaceSubClass 2>/dev/null || true)" = 42 ]; then
        log "Returning analog Pigeon to BootROM"
        echo 0 > /sys/class/gpio/gpio0/value
        sleep 0.2
        echo 1 > /sys/class/gpio/gpio0/value
    fi
    setprop dji.sdrs_agent_service 1
    for _ in $(seq 1 25); do
        sleep 1
        if [ "$(getprop init.svc.dji_sdrs_agent)" = running ] &&
           [ "$(cat /sys/bus/usb/devices/2-1/idVendor 2>/dev/null || true)" = 2ca3 ] &&
           [ "$(cat /sys/bus/usb/devices/2-1/idProduct 2>/dev/null || true)" = 5002 ] &&
           [ "$(cat /sys/bus/usb/devices/2-1:1.6/bInterfaceSubClass 2>/dev/null || true)" = 43 ]; then
            log "DJI radio service and stock USB interface restored"
            exit 0
        fi
    done
    log "Stock radio did not return within 25 seconds"
    exit 10
fi
case "${1:-}" in ""|--sender-only|--tune) ;; *) exit 2 ;; esac

grep -q "^tmpfs $STAGE tmpfs " /proc/mounts || { log "RAM stage missing"; exit 11; }

# The two files live on different Linux systems. ADB must explicitly forward
# the request to Pigeon. Its legacy shell doesn't propagate remote exit codes.
die() { "$PIGEON_ADB" "$PIGEON_NODE" "$1"; }
request_nf() {
    nf=$1
    case "$nf" in [2][0-9][0-9][0-9]) ;; *) return 1 ;; esac
    [ "$nf" -ge 2284 ] && [ "$nf" -le 2783 ] || return 1
    req="$STAGE/pigeon_nf.req"
    printf '%s\n' "$nf" > "$req.next" && mv "$req.next" "$req" || return 1
    value=$(cat "$req") || return 1
    [ "$value" = "$nf" ] || return 1
    die "echo $value >/tmp/pigeon_nf.next && mv /tmp/pigeon_nf.next /tmp/pigeon_nf && cat /tmp/pigeon_nf" |
        tr -d '\r' | grep -qx "$nf" || return 1
    log "NF $nf delivered to Pigeon; check sync for RF lock"
}

# The new sender applies the initial NF before the first USB write and
# truncates its log at launch. File readback alone says nothing about the
# mailbox. Check the most recent reply, including timeout and fault reports.
initial_nf_applied() {
    requested=$1
    reply=$(die 'busybox grep set_nf /tmp/iq_tx.log | busybox tail -n 1' | tr -d '\r') || return 1
    [ "$reply" = "[pigeon_iq_tx] set_nf=$requested faults=0 mb9=$requested" ]
}

# This command must never fall through to reset or sender installation.
if [ "${1:-}" = "--tune" ]; then
    [ "$#" -eq 2 ] && [ -f "$STAGE/pigeon_nf.ready" ] || exit 12
    d=/sys/bus/usb/devices/2-1
    iface="$d:1.6"
    [ "$(getprop init.svc.dji_sdrs_agent)" = stopped ] &&
        [ "$(cat "$d/idVendor")" = 2ca3 ] && [ "$(cat "$d/idProduct")" = 5002 ] &&
        [ "$(cat "$iface/bInterfaceClass")" = ff ] &&
        [ "$(cat "$iface/bInterfaceSubClass")" = 42 ] &&
        [ "$(cat "$iface/bInterfaceProtocol")" = 01 ] &&
        [ -d "$iface/ep_06" ] && [ -d "$iface/ep_87" ] || exit 7
    PIGEON_NODE=$(printf '/dev/bus/usb/%03d/%03d' "$(cat "$d/busnum")" "$(cat "$d/devnum")")
    request_nf "$2" || exit 9
    exit 0
fi
case "$FREQ" in 5[0-9][0-9][0-9]) ;; *) exit 2 ;; esac
[ "$FREQ" -ge 5470 ] && [ "$FREQ" -le 5969 ] || exit 2
rm -f "$STAGE/pigeon_nf.ready"

# Normal image: MUST be the ADB-patched volatile version. Stock normal.img does
# NOT have the ADB interface 6 patch (setup_usb.sh), so the die boots with
# subclass 43 instead of 42, and pigeon_adb cannot connect. This was the root
# cause of "pigeon_adb: recv timeout/error" failures.
NORMAL_IMG="$STAGE/normal_volatile.img"
if [ ! -f "$NORMAL_IMG" ]; then
    log "ERROR: $NORMAL_IMG missing. Run g2_pigeon_stage.sh from Mac first."
    log "Stock normal.img does NOT work — it lacks the ADB interface 6 patch."
    exit 2
fi
# Info image: prefer volatile, fall back to stock.
INFO_IMG="$STAGE/info_volatile.img"
if [ ! -f "$INFO_IMG" ]; then
    INFO_IMG="/vendor/modem_firmware/pigeon/info.img"
    log "Using stock info.img (no volatile staged)"
fi

# Verify required files exist
for f in "$DIE_PROBE" "$NORMAL_IMG" "$STAGE/cp_volatile.img" "$INFO_IMG"; do
    if [ ! -f "$f" ]; then
        log "ERROR: missing $f — run g2_pigeon_stage.sh from Mac first."
        exit 2
    fi
done

case "$HALVES" in ''|*[!0-9]*) exit 2;; esac
[ "$HALVES" -ge 32 ] && [ "$HALVES" -le 300 ] || exit 2
[ -x "$PIGEON_ADB" ] && [ -s "$PIGEON_IQ" ] || exit 2

# Bench mode attaches to an existing Linux die without resetting or loading LK.
if [ "${1:-}" != "--sender-only" ]; then
log "Starting Pigeon analog bringup (freq=${FREQ} MHz)..."

# Step 1: Stop dji_sdrs_agent and reset Pigeon die to BootROM
log "[1/5] Stopping dji_sdrs_agent + pulsing gpio0 -> BootROM..."
setprop dji.sdrs_agent_service 0
sleep 1
[ "$(getprop init.svc.dji_sdrs_agent)" = stopped ] || { log "DJI agent still active"; exit 3; }

echo 0 > /sys/class/gpio/export 2>/dev/null || true
echo out > /sys/class/gpio/gpio0/direction
echo 0 > /sys/class/gpio/gpio0/value
sleep 1
echo 1 > /sys/class/gpio/gpio0/value

# Wait for BootROM (2ca3:0040)
log "[2/5] Waiting for BootROM (2ca3:0040)..."
BR_NODE=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    sleep 1
    for d in /sys/bus/usb/devices/*; do
        [ -f "$d/idVendor" ] || continue
        v=$(cat "$d/idVendor" 2>/dev/null)
        p=$(cat "$d/idProduct" 2>/dev/null)
        if [ "$v" = "2ca3" ] && [ "$p" = "0040" ]; then
            b=$(cat "$d/busnum")
            n=$(cat "$d/devnum")
            BR_NODE=$(printf '/dev/bus/usb/%03d/%03d' "$b" "$n")
            break 2
        fi
    done
done
if [ -z "$BR_NODE" ]; then
    log "ERROR: BootROM (2ca3:0040) not found after 10s. Re-enabling agent."
    setprop dji.sdrs_agent_service 1
    exit 3
fi
log "  BootROM at $BR_NODE"

# Step 3: brload bootarea.img -> LK (18d1:d00d)
log "[3/5] brload bootarea.img -> LK..."
DIE_PROBE_ALLOW_SEND=1 $DIE_PROBE "$BR_NODE" brload "$BOOTAREA" || {
    log "ERROR: brload failed. Re-enabling agent."
    setprop dji.sdrs_agent_service 1
    exit 4
}

# Wait for LK (18d1:d00d)
LK_NODE=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    sleep 1
    for d in /sys/bus/usb/devices/*; do
        [ -f "$d/idVendor" ] || continue
        v=$(cat "$d/idVendor" 2>/dev/null)
        p=$(cat "$d/idProduct" 2>/dev/null)
        if [ "$v" = "18d1" ] && [ "$p" = "d00d" ]; then
            b=$(cat "$d/busnum")
            n=$(cat "$d/devnum")
            LK_NODE=$(printf '/dev/bus/usb/%03d/%03d' "$b" "$n")
            break 2
        fi
    done
done
if [ -z "$LK_NODE" ]; then
    log "ERROR: LK (18d1:d00d) not found. Re-enabling agent."
    setprop dji.sdrs_agent_service 1
    exit 5
fi
log "  LK at $LK_NODE"

# Step 4: Volatile fastboot flash (6 DDR partitions, NO modem-pub_key)
log "[4/5] Volatile fastboot flash (6 partitions, NO modem-pub_key)..."
$FASTBOOT flash modem-share_info "$INFO_IMG"
$FASTBOOT flash modem-rta7_nvram /cali/sdr/nvram/rta7_nvram_r2.bin
$FASTBOOT flash modem-rf_nvram /cali/sdr/nvram/rf_nvram.bin
$FASTBOOT flash modem-amt /cali/sdr/nvram/amt.bin
$FASTBOOT flash modem-package "$STAGE/cp_volatile.img"
# modem-normal boots Linux on the die — may disconnect fastboot
$FASTBOOT flash modem-normal "$NORMAL_IMG" || true
# LK needs time to process the flash; wait for it to re-enumerate at d00d
sleep 5
for _ in 1 2 3 4 5 6 7 8 9 10; do
    for d in /sys/bus/usb/devices/*; do
        [ "$(cat "$d/idProduct" 2>/dev/null)" = "d00d" ] && {
            $FASTBOOT continue 2>/dev/null && log "fastboot continue sent" || true
            break 2
        }
    done
    sleep 2
done

# Wait for Pigeon Linux (2ca3:5002)
fi

log "[5/5] Waiting for Pigeon Linux (2ca3:5002)..."
PIGEON_NODE=""
for _ in $(seq 1 40); do
    sleep 1
    for d in /sys/bus/usb/devices/*; do
        [ -f "$d/idVendor" ] || continue
        v=$(cat "$d/idVendor" 2>/dev/null)
        p=$(cat "$d/idProduct" 2>/dev/null)
        if [ "$v" = "2ca3" ] && [ "$p" = "5002" ]; then
            b=$(cat "$d/busnum")
            n=$(cat "$d/devnum")
            PIGEON_NODE=$(printf '/dev/bus/usb/%03d/%03d' "$b" "$n")
            break 2
        fi
    done
done
if [ -z "$PIGEON_NODE" ]; then
    log "ERROR: Pigeon (2ca3:5002) not found after 40s."
    if [ "${1:-}" != "--sender-only" ]; then setprop dji.sdrs_agent_service 1; fi
    exit 6
fi
log "  Pigeon online at $PIGEON_NODE"

# Re-enable dji_sdrs_agent for keepalive: without it the die resets after ~45s.
# The agent uses other interfaces; interface 6 (ADB) stays free for us.
if [ "${1:-}" != "--sender-only" ]; then
    setprop dji.sdrs_agent_service 1
    sleep 2
    log "  dji_sdrs_agent re-enabled for keepalive"
fi

iface="$d/$(basename "$d"):1.6"
if [ "$(cat "$iface/bInterfaceClass")" != ff ] ||
   [ "$(cat "$iface/bInterfaceSubClass")" != 42 ] ||
   [ "$(cat "$iface/bInterfaceProtocol")" != 01 ] ||
   [ ! -d "$iface/ep_06" ] || [ ! -d "$iface/ep_87" ]; then
    log "Interface 6 is not the expected ADB transport; leaving it alone"
    exit 7
fi
# Each call opens a fresh shell. Wait for adbd, then send bounded base64
# chunks. The legacy shell protocol does not report remote exit status.
ready=0
for _ in 1 2 3; do
    if die 'echo READY' | grep -q READY; then ready=1; break; fi
    sleep 1
done
[ "$ready" = 1 ] || exit 7
# Kill ALL stock usb_bulk_raw processes — they hold the functionfs endpoints
# and block pigeon_iq_tx from opening /dev/usb-ffs/bulk10/ep2.
die 'for p in $(busybox pidof usb_bulk_raw); do kill -9 $p 2>/dev/null; done' || true
sleep 1
die 'touch /tmp/pigeon_stop; sleep 1; rm -f /tmp/tx.b64 /tmp/pigeon_stop' || exit 7
payload=$(busybox base64 "$PIGEON_IQ" | tr -d '\r\n')
[ -n "$payload" ] || exit 7
while [ -n "$payload" ]; do
    # Android mksh supports substring expansion. Avoid 16 extra shell pipelines.
    # shellcheck disable=SC3057
    chunk=${payload:0:1600}
    die "printf %s '$chunk' >> /tmp/tx.b64" || exit 7
    # shellcheck disable=SC3057
    payload=${payload:1600}
done
expected=$(busybox md5sum "$PIGEON_IQ" | cut -d ' ' -f1)
actual=$(die 'busybox base64 -d /tmp/tx.b64 > /tmp/iq.new && chmod 755 /tmp/iq.new && busybox md5sum /tmp/iq.new' | cut -d ' ' -f1)
[ -n "$expected" ] && [ "$expected" = "$actual" ] || { log "transfer mismatch"; exit 8; }
log "Sender verified, starting with halves=$HALVES"
die 'mv /tmp/iq.new /tmp/pigeon_iq_tx && rm -f /tmp/tx.b64' || exit 8
initial_nf=$((2284 + FREQ - 5470))
request_nf "$initial_nf" || exit 9
die "busybox nohup /tmp/pigeon_iq_tx $HALVES </dev/null >/tmp/iq_tx.log 2>&1 & echo \$! >/tmp/iq.pid" || log "launch channel closed unexpectedly, checking PID"
sleep 1
# The PID belongs to the remote shell.
# shellcheck disable=SC2016
die 'p=$(cat /tmp/iq.pid); test "$(busybox readlink /proc/$p/exe)" = /tmp/pigeon_iq_tx && echo RUNNING' | grep -q RUNNING || {
    die 'busybox tail -n 4 /tmp/iq_tx.log'
    exit 8
}
if ! initial_nf_applied "$initial_nf"; then
    sleep 1
    if ! initial_nf_applied "$initial_nf"; then
        log "No successful Pigeon mailbox reply for initial NF $initial_nf"
        die 'touch /tmp/pigeon_stop' || true
        exit 9
    fi
fi
log "Pigeon mailbox accepted initial NF $initial_nf with zero faults. RF sync still required."
touch "$STAGE/pigeon_nf.ready"
log "Pigeon sender running. Host must verify bulk throughput."
