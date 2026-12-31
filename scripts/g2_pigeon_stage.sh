#!/usr/bin/env bash
# g2_pigeon_stage.sh — Build volatile Pigeon images + push all artifacts to G2.
# Runs from Mac. Must be called once per boot before analog activation.
#
# This script is the missing link between pigeon_patch_analog.py (which builds
# the ADB-patched volatile images offline) and pigeon_ondevice.sh (which runs
# the bring-up on-device). Without it, pigeon_ondevice.sh falls back to stock
# normal.img which does NOT have the ADB interface patch, causing pigeon_adb
# to timeout with "recv timeout/error" (interface 6 subclass 43 instead of 42).
#
# Usage:
#   ./scripts/g2_pigeon_stage.sh --vendor-dir ~/Developer/g2-firmware-archive/pull/vendor/modem_firmware/pigeon/pigeon
#   ./scripts/g2_pigeon_stage.sh --freq 5658 --serial 987654321ABCDEF --vendor-dir ...
#   ./scripts/g2_pigeon_stage.sh --verify   # check staging without rebuilding
#
# Safety: never touches /system /vendor bootloader OTP efuse RPMB. Only writes
# to /data/tinkerglass/pigeon/ (tmpfs).
#
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PRODUCT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ODJI_DIR="$PRODUCT_DIR/../sources/repos/opendji"
SDR_DIR="$ODJI_DIR/sdr"
PIGEON_TOOLS="$ODJI_DIR/tools/pigeon"
DIE_USB_DIR="$SDR_DIR/die-usb"
OGS_DIR="$PRODUCT_DIR/../sources/repos/dji-firmware-tools"
ADB="${ADB:-adb}"
SERIAL="${TG_SERIAL:-}"
FREQ_MHZ="${TG_FREQ:-5658}"
OUT_IMGS="/tmp/pigeon_analog_imgs"
STAGE_DEVICE="/data/tinkerglass/pigeon"
VENDOR_DIR=""
MODE="stage"
LOCK_5G8=""

adb_cmd() {
    local args=("$ADB")
    [ -n "$SERIAL" ] && args+=("-s" "$SERIAL")
    args+=("$@")
    "${args[@]}"
}
adb_sh() { adb_cmd shell "$@"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --verify)      MODE="verify"; shift ;;
        --freq)        FREQ_MHZ="$2"; shift 2 ;;
        --serial)      SERIAL="$2"; shift 2 ;;
        --vendor-dir)  VENDOR_DIR="$2"; shift 2 ;;
        --lock-5g8)    LOCK_5G8="--lock-5g8-search"; shift ;;
        *) echo "Usage: $0 --vendor-dir <path> [--freq MHz] [--serial SERIAL] [--lock-5g8] [--verify]" >&2; exit 1 ;;
    esac
done

require_g2() {
    local dev
    dev=$(adb_sh "getprop ro.product.device" 2>/dev/null | tr -d '\r')
    if [ "$dev" != "e3t_zv900" ]; then
        echo "ERROR: device='$dev', expected e3t_zv900 (Goggles 2). Refusing." >&2
        exit 1
    fi
}

if [ "$MODE" = "verify" ]; then
    echo "=== Verifying G2 Pigeon staging ==="
    require_g2
    adb_sh "
        stage='$STAGE_DEVICE'
        echo 'tmpfs:' && grep -c \"^tmpfs \$stage tmpfs\" /proc/mounts
        for f in normal_volatile.img cp_volatile.img info_volatile.img die_probe pigeon_adb pigeon_iq_tx pigeon_ondevice.sh; do
            if [ -f \"\$stage/\$f\" ] && [ -s \"\$stage/\$f\" ]; then
                sz=\$(stat -c%s \"\$stage/\$f\" 2>/dev/null || wc -c < \"\$stage/\$f\")
                echo \"OK: \$f (\$sz bytes)\"
            else
                echo \"MISSING: \$f\"
            fi
        done
    "
    exit 0
fi

# Require vendor-dir for staging
if [ -z "$VENDOR_DIR" ]; then
    echo "ERROR: --vendor-dir is required (path to stock pigeon firmware: normal.img, cp.img, info.img)" >&2
    exit 1
fi
for f in normal.img cp.img info.img; do
    if [ ! -f "$VENDOR_DIR/$f" ]; then
        echo "ERROR: $VENDOR_DIR/$f not found. Pull from /vendor/modem_firmware/pigeon/ first." >&2
        exit 1
    fi
done

# Verify tools exist
for f in "$SDR_DIR/pigeon_adb" "$SDR_DIR/pigeon_iq_tx" "$SDR_DIR/pigeon_rta7_hook.bin" "$DIE_USB_DIR/die_probe"; do
    if [ ! -f "$f" ]; then
        echo "Building OpenDJI Pigeon tools..."
        (cd "$SDR_DIR" && sh build.sh)
        break
    fi
done
[ -f "$DIE_USB_DIR/die_probe" ] || { echo "ERROR: die_probe not built" >&2; exit 1; }

echo "=== G2 Pigeon Staging ==="
echo "freq=${FREQ_MHZ} MHz  vendor=$VENDOR_DIR"

# Step 1: Build volatile plaintext images
echo "[1/4] Building volatile plaintext images (freq=${FREQ_MHZ} MHz)..."
mkdir -p "$OUT_IMGS"
uv run --with cryptography python3 "$PIGEON_TOOLS/pigeon_patch_analog.py" \
    --vendor-dir "$VENDOR_DIR" \
    --ogs-path "$OGS_DIR" \
    --hook-bin "$SDR_DIR/pigeon_rta7_hook.bin" \
    --freq "$FREQ_MHZ" \
    --out-dir "$OUT_IMGS" \
    $LOCK_5G8

for f in normal_adb_plain.img cp_analog_plain.img info_plain.img; do
    [ -f "$OUT_IMGS/$f" ] || { echo "ERROR: $OUT_IMGS/$f not produced" >&2; exit 1; }
done
echo "  Built: $(ls -lh "$OUT_IMGS"/*.img | awk '{print $NF, $5}' | tr '\n' ' ')"

# Step 2: Verify target is G2
echo "[2/4] Connecting to Goggles 2..."
require_g2

# Step 3: Mount tmpfs + push
echo "[3/4] Mounting tmpfs at $STAGE_DEVICE and pushing artifacts..."
adb_sh "
    mkdir -p '$STAGE_DEVICE'
    if ! grep -q '^tmpfs $STAGE_DEVICE tmpfs ' /proc/mounts; then
        HOLD='${STAGE_DEVICE}_hold'
        mkdir -p \"\$HOLD\"
        # Preserve any existing files
        cp -a '$STAGE_DEVICE/.' \"\$HOLD/\" 2>/dev/null || true
        mount -t tmpfs -o size=40m,mode=0755 tmpfs '$STAGE_DEVICE'
        cp -a \"\$HOLD/.\" '$STAGE_DEVICE/' 2>/dev/null || true
        rm -rf \"\$HOLD\"
    fi
    echo tmpfs-ready
"

# Push volatile images (renamed to match pigeon_ondevice.sh expectations)
adb_cmd push "$OUT_IMGS/normal_adb_plain.img" "$STAGE_DEVICE/normal_volatile.img" >/dev/null
adb_cmd push "$OUT_IMGS/cp_analog_plain.img"  "$STAGE_DEVICE/cp_volatile.img" >/dev/null
adb_cmd push "$OUT_IMGS/info_plain.img"        "$STAGE_DEVICE/info_volatile.img" >/dev/null

# Push binaries
adb_cmd push "$DIE_USB_DIR/die_probe"  "$STAGE_DEVICE/die_probe" >/dev/null
adb_cmd push "$SDR_DIR/pigeon_adb"     "$STAGE_DEVICE/pigeon_adb" >/dev/null
adb_cmd push "$SDR_DIR/pigeon_iq_tx"   "$STAGE_DEVICE/pigeon_iq_tx" >/dev/null

# Push on-device bringup script
adb_cmd push "$SCRIPT_DIR/g2_pigeon_ondevice.sh" "$STAGE_DEVICE/pigeon_ondevice.sh" >/dev/null

# Set permissions
adb_sh "chmod 755 '$STAGE_DEVICE/die_probe' '$STAGE_DEVICE/pigeon_adb' '$STAGE_DEVICE/pigeon_iq_tx' '$STAGE_DEVICE/pigeon_ondevice.sh'"

# Step 4: Verify
echo "[4/4] Verifying staged artifacts..."
result=$(adb_sh "
    cd '$STAGE_DEVICE' || exit 1
    ok=0 fail=0
    for f in normal_volatile.img cp_volatile.img info_volatile.img die_probe pigeon_adb pigeon_iq_tx pigeon_ondevice.sh; do
        if [ -f \"\$f\" ] && [ -s \"\$f\" ]; then
            ok=\$((ok+1))
        else
            echo \"MISSING: \$f\" >&2
            fail=\$((fail+1))
        fi
    done
    echo \"\${ok}/7 files staged\"
    [ \"\$fail\" -eq 0 ] || exit 1
    # Verify tmpfs
    grep -q '^tmpfs $STAGE_DEVICE tmpfs ' /proc/mounts && echo 'tmpfs: OK' || echo 'tmpfs: MISSING'
" 2>&1)
echo "  $result"

echo ""
echo "=== Staging Complete ==="
echo "  All artifacts at $STAGE_DEVICE (tmpfs, volatile)"
echo "  normal_volatile.img has ADB patch (interface 6 subclass 42)"
echo "  cp_volatile.img has RTA7 hook + 5.8 GHz band-lock (freq=${FREQ_MHZ} MHz)"
echo "  Power cycle = 100% stock (tmpfs cleared)"
echo ""
echo "  Next: activate analog via TG console or:"
echo "    adb shell '$STAGE_DEVICE/pigeon_ondevice.sh'"
