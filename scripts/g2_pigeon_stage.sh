#!/usr/bin/env bash
# g2_pigeon_stage.sh — Build volatile Pigeon images + push all artifacts to G2.
# A pre-existing, dedicated RAM filesystem is mandatory. Never create a
# staging directory or backup on persistent storage. A path check cannot
# guarantee that the mount or the device stays the same across ADB calls.
# Usage:
#   ./scripts/g2_pigeon_stage.sh --vendor-dir ~/Developer/g2-firmware-archive/pull/vendor/modem_firmware/pigeon/pigeon
#   ./scripts/g2_pigeon_stage.sh --freq 5658 --serial 987654321ABCDEF --vendor-dir ...
#   ./scripts/g2_pigeon_stage.sh --verify          # compare RAM files with the last local receipt
#   ./scripts/g2_pigeon_stage.sh --verify-running  # also check the live sender and boot record
#
# Safety: never touches /system /vendor bootloader OTP efuse RPMB. Only writes
# to /data/tinkerglass/pigeon/ (tmpfs).
#
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PRODUCT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/g2_pigeon_stock.sh"
ODJI_DIR="$PRODUCT_DIR/../sources/repos/opendji"
BENCH="$PRODUCT_DIR/out/g2-bench"
PIGEON_TOOLS="$ODJI_DIR/tools/pigeon"
OGS_DIR="$PRODUCT_DIR/../sources/repos/dji-firmware-tools"
ADB="${ADB:-adb}"
SERIAL="${TG_SERIAL:-}"
FREQ_MHZ="${TG_FREQ:-5658}"
RECEIPT="$BENCH/last-stage.sha256"
STAGE_DEVICE="/data/tinkerglass/pigeon"
VENDOR_DIR="${TG_PIGEON_VENDOR_DIR:-}"
MODE="stage"
LOCK_5G8="--lock-5g8-search"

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
        --verify-running) MODE="running"; shift ;;
        --freq)        FREQ_MHZ="$2"; shift 2 ;;
        --serial)      SERIAL="$2"; shift 2 ;;
        --vendor-dir)  VENDOR_DIR="$2"; shift 2 ;;
        --lock-5g8)    LOCK_5G8="--lock-5g8-search"; shift ;;
        --no-lock-5g8) LOCK_5G8=""; shift ;;
        *) echo "Usage: $0 --vendor-dir <path> [--freq MHz] [--serial SERIAL] [--lock-5g8|--no-lock-5g8] [--verify|--verify-running]" >&2; exit 1 ;;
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


# Check a positive marker as older shell transports can lose exit status.
# Reject a missing, shadowed or aliased mount and linked output files.
check_stage() {
    local mode="$1" marker
    require_g2
    marker=$(adb_sh "
        stage='$STAGE_DEVICE'
        cd \"\$stage\" && [ \"\$(pwd -P)\" = \"\$stage\" ] || exit 1
        count=0
        while read -r src path kind rest; do
            case \"\$path\" in
                \"\$stage\") [ \"\$kind\" = tmpfs ] || exit 1; count=\$((count+1)) ;;
                \"\$stage\"/*) exit 1 ;;
            esac
        done < /proc/mounts
        [ \"\$count\" = 1 ] || exit 1
        for f in normal_volatile.img cp_volatile.img info_volatile.img die_probe pigeon_adb pigeon_iq_tx pigeon_ondevice.sh receiver.sha256; do
            [ ! -L \"\$f\" ] || exit 1
            if [ '$mode' = complete ] || [ -e \"\$f\" ]; then
                [ -f \"\$f\" ] && [ -s \"\$f\" ] || exit 1
            fi
        done
        echo stage-checked
    " | tr -d '\r') || return 1
    [ "$marker" = stage-checked ]
}
check_stage_or_stop() {
    if ! check_stage "$1"; then
        echo "ERROR: cannot verify dedicated tmpfs and safe $1 staging files. Stopping." >&2
        exit 1
    fi
}

verify_files() {
    local expected actual
    check_stage_or_stop complete
    [ -s "$1" ] || { echo "Missing Mac staging receipt: $1" >&2; exit 1; }
    expected=$(cat "$1")
    actual=$(adb_sh "cd '$STAGE_DEVICE' && busybox sha256sum pigeon_iq_tx cp_volatile.img receiver.sha256 pigeon_ondevice.sh normal_volatile.img info_volatile.img die_probe pigeon_adb" | tr -d '\r')
    if [ "$actual" != "$expected" ]; then
        echo "Stage differs from the local build or SHA-256 unavailable. Running identity unknown." >&2
        exit 1
    fi
    echo "Eight RAM files match the local build. Active Pigeon firmware unverified."
}

if [ "$MODE" != "stage" ]; then
    stock=$(g2_stock_identity) || { echo "Unable to verify current stock set." >&2; exit 1; }
    if [ ! -s "$RECEIPT.stock" ] || [ "$stock" != "$(cat "$RECEIPT.stock")" ]; then
        echo "No matching stock build receipt. Restage with verified inputs." >&2
        exit 1
    fi
    verify_files "$RECEIPT"
    if [ "$MODE" = running ]; then
        require_g2
        reply=$(adb_sh "/system/bin/sh '$STAGE_DEVICE/pigeon_ondevice.sh' --verify-running" | tr -d '\r')
        printf '%s\n' "$reply"
        [[ "${reply##*$'\n'}" = PIGEON_SENDER_MATCH ]] || exit 1
    fi
    exit 0
fi
check_stage_or_stop existing

# Require vendor-dir for staging
if [ -z "$VENDOR_DIR" ]; then
    echo "ERROR: --vendor-dir is required (path to stock pigeon firmware: normal.img, cp.img, info.img)" >&2
    exit 1
fi
stock=$(g2_check_stock "$VENDOR_DIR") || exit 1

# Always rebuild die-side tools to prevent stale binaries after branch changes
SDR_DIR=$(bash "$SCRIPT_DIR/g2_pigeon_build.sh")
DIE_USB_DIR="$SDR_DIR/die-usb"
OUT_IMGS="$SDR_DIR/images"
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

python3 -I "$SCRIPT_DIR/g2_pigeon_pair.py" "$SDR_DIR" --cp "$OUT_IMGS/cp_analog_plain.img" --receipt > "$OUT_IMGS/receiver.sha256"
# Keep an independent copy on the Mac. Compare against device reads, never a receipt read back from the device.
{
    cat "$OUT_IMGS/receiver.sha256"
    for entry in "$OUT_IMGS/receiver.sha256" "$SCRIPT_DIR/g2_pigeon_ondevice.sh" "$OUT_IMGS/normal_adb_plain.img" "$OUT_IMGS/info_plain.img" "$DIE_USB_DIR/die_probe" "$SDR_DIR/pigeon_adb"; do
        name=${entry##*/}
        case "$name" in
            g2_pigeon_ondevice.sh) name=pigeon_ondevice.sh ;;
            normal_adb_plain.img) name=normal_volatile.img ;;
            info_plain.img) name=info_volatile.img ;;
        esac
        hash=$(shasum -a 256 "$entry")
        printf '%s  %s\n' "${hash%% *}" "$name"
    done
} > "$OUT_IMGS/stage.sha256"

# Step 2: Verify target is G2
echo "[2/4] Connecting to Goggles 2..."
require_g2

# Step 3: Never proceed on a fallback storage path.
echo "[3/4] Rechecking the RAM filesystem..."
check_stage_or_stop existing

g2_check_stock "$VENDOR_DIR" "$stock" >/dev/null || exit 1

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

adb_cmd push "$OUT_IMGS/receiver.sha256" "$STAGE_DEVICE/receiver.sha256" >/dev/null

# Set permissions
adb_sh "chmod 755 '$STAGE_DEVICE/die_probe' '$STAGE_DEVICE/pigeon_adb' '$STAGE_DEVICE/pigeon_iq_tx' '$STAGE_DEVICE/pigeon_ondevice.sh'"

# Step 4: Verify
echo "[4/4] Verifying staged artifacts..."
verify_files "$OUT_IMGS/stage.sha256"
cp "$OUT_IMGS/stage.sha256" "$OUT_IMGS/verified.sha256"
printf '%s\n' "$stock" >"$OUT_IMGS/stock.sha256"
mv "$OUT_IMGS/verified.sha256" "$RECEIPT"
mv "$OUT_IMGS/stock.sha256" "$RECEIPT.stock"
