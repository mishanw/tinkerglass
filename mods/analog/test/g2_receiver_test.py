# SPDX-License-Identifier: AGPL-3.0-or-later
"""Offline staging and sender checks. Every device command is a fixture."""
from hashlib import sha256
from pathlib import Path
import os
import shutil
import subprocess
import tempfile

SOURCE = Path(__file__).resolve().parents[3] / "scripts"


def run(*args, ok=True, **env):
    result = subprocess.run(args, env=dict(os.environ, **env), capture_output=True, text=True, timeout=15)
    assert (result.returncode == 0) == ok, (args[0], result.returncode, result.stdout, result.stderr)
    return result.stdout


def write_exe(path, body):
    path.write_text("#!/bin/bash\nset -eu\n" + body)
    path.chmod(0o755)


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    s = root / "scripts"
    s.mkdir()
    for name in ("g2_pigeon_stage.sh", "g2_pigeon_ondevice.sh", "g2_pigeon_stock.sh"):
        shutil.copyfile(SOURCE/name, s/name)
    build = root / "out/g2-bench/fixture"
    (build/"die-usb").mkdir(parents=True)
    files = {"pigeon_iq_tx": b"sender", "pigeon_rta7_hook.bin": b"oneHook"}
    for name, data in files.items():
        (build/name).write_bytes(data)
    (build/"die-usb/die_probe").write_bytes(b"probe")
    (build/"pigeon_adb").write_bytes(b"transport")
    # Use test-only hashes in the isolated copy.
    pair = (SOURCE/"g2_pigeon_pair.py").read_text()
    for name, data in files.items():
        i = pair.index(f'"{name}": "') + len(f'"{name}": "')
        pair = pair[:i] + sha256(data).hexdigest() + pair[i+64:]
    script = s/"g2_pigeon_pair.py"
    script.write_text(pair)
    cp = root/"cp.img"
    check = ("python3", "-I", str(script), str(build), "--cp", str(cp))
    for copies in (0, 1, 2):
        cp.write_bytes(b"fixture" + files["pigeon_rta7_hook.bin"] * copies)
        run(*check, ok=copies == 1)
    cp.write_bytes(b"fixtureoneHook")
    (build/"pigeon_iq_tx").write_bytes(b"sendeX")
    run(*check, ok=False)
    (build/"pigeon_iq_tx").write_bytes(b"sender")
    for n in ("normal.img", "info.img"):
        (root/n).write_text(n)
    stage = root/"stage"
    stage.mkdir()
    write_exe(s/"g2_pigeon_build.sh", 'echo "$FIXTURE/out/g2-bench/fixture"')
    write_exe(root/"uv", '''d="$FIXTURE/out/g2-bench/fixture/images"
cp "$FIXTURE/cp.img" "$d/cp_analog_plain.img"
cp "$FIXTURE/normal.img" "$d/normal_adb_plain.img"
cp "$FIXTURE/info.img" "$d/info_plain.img"
''')
    write_exe(root/"adb", '''cd "$FIXTURE/stage"
case "$1" in
  push) cp "$2" "./${3##*/}" ;;
  shell) case "$2" in
    *ro.build.version.incremental*)
        cd "$FIXTURE"
        echo "${STOCK_BUILD:-39158}"
        shasum -a 256 normal.img cp.img info.img
        if [ -n "${EXTRA:-}" ]; then echo extra; fi ;;
    *getprop*) echo "${MODEL:-e3t_zv900}" ;;
    *stage-checked*) echo "${STAGE_RESULT:-stage-checked}" ;;
    *sha256sum*) shasum -a 256 ${2##*sha256sum } ;;
    *verify-running*) echo "${REPLY:-missing}" ;;
    chmod*) : ;;
    *) exit 90 ;;
  esac ;;
  *) exit 91 ;;
esac
''')
    env = dict(FIXTURE=tmp, ADB=str(root/"adb"), PATH=tmp+":"+os.environ["PATH"], TG_SERIAL="")
    cmd = ("bash", str(s/"g2_pigeon_stage.sh"))
    run(*cmd, "--vendor-dir", tmp, MODEL="e3t_zv902", ok=False, **env)
    run(*cmd, "--vendor-dir", tmp, STAGE_RESULT="missing", ok=False, **env)
    run(*cmd, "--vendor-dir", tmp, EXTRA="1", ok=False, **env)
    wrong = root / "mixed"
    wrong.mkdir()
    for name in ("normal.img", "cp.img", "info.img"):
        shutil.copyfile(root / name, wrong / name)
    (wrong / "cp.img").write_bytes(b"mismatched")
    run(*cmd, "--vendor-dir", str(wrong), ok=False, **env)
    assert not list(stage.iterdir())
    run(*cmd, "--vendor-dir", tmp, **env)
    run(*cmd, "--verify", STOCK_BUILD="6165", ok=False, **env)
    run(*cmd, "--verify", **env)
    run(*cmd, "--verify-running", ok=False, **env)
    run(*cmd, "--verify-running", REPLY="PIGEON_SENDER_MATCH", **env)
    ondevice = (s/"g2_pigeon_ondevice.sh").read_text()
    code = ondevice[ondevice.index("check_sender()"):ondevice.index("request_nf()")]
    # Exercise the remote shell string against a simulated process, not /proc.
    fixture = '''set -eu
STAGE="$FIXTURE/stage"
PIGEON_IQ="$STAGE/pigeon_iq_tx"
busybox() { shift; shasum -a 256 "$@"; }
die() (
    cat() { echo "${FAKE_PID:-123}"; }
    busybox() {
        case "$1" in
          readlink) echo "${FAKE_PATH:-/tmp/pigeon_iq_tx}" ;;
          sha256sum) shasum -a 256 "${FAKE_EXE:-$PIGEON_IQ}" ;;
          *) return 2 ;;
        esac
    }
    eval "$1"
)
log() { echo "$*"; }
''' + code
    live = ("bash", "-c", fixture, "fixture", "--verify-running")
    run(*live, ok=False, **env)
    shutil.copyfile(stage/"receiver.sha256", stage/"pigeon_nf.ready")
    assert "PIGEON_SENDER_MATCH" in run(*live, **env)
    run(*live, FAKE_PID="bad", ok=False, **env)
    run(*live, FAKE_PATH="/tmp/pigeon_iq_tx (deleted)", ok=False, **env)
    run(*live, FAKE_EXE=str(cp), ok=False, **env)
    # The real sender polls once per chunk. Drain until the latest reply
    # agrees with the request. File delivery alone never qualifies.
    verify = ondevice[ondevice.index("nf_applied()"):ondevice.index("# This command must never")]
    fixture = r"""set -eu
STAGE="$FIXTURE/stage"
log() { echo "$*"; }
sleep() { echo waited >> "$FIXTURE/clock"; }
die() {
    if [ -n "${LATE:-}" ] && [ ! -e "$FIXTURE/clock" ]; then echo old; return; fi
    printf '%s\n' "$REPLIES" | grep set_nf | tail -n 1
}
""" + verify + "exit 91"
    check = ("bash", "-c", fixture, "fixture", "--verify-nf", "2472")
    good = "[pigeon_iq_tx] set_nf=2472 faults=0 mb9=2472"
    req = stage/"pigeon_nf.req"
    req.write_text("2472\n")
    assert "acknowledged" in run(*check, REPLIES=good, LATE="1", **env)
    assert (root/"clock").read_text() == "waited\n"
    for bad in ("", good.replace("2472", "2616"), good.replace("faults=0", "faults=1"),
                good.replace("mb9=2472", "mb9=2616"), good+"\n[pigeon_iq_tx] set_nf timeout"):
        run(*check, REPLIES=bad, ok=False, **env)
    req.write_text("2616\n")
    run(*check, REPLIES=good, ok=False, **env)
    # Standalone bench checks use only the fixture transport, even for ADB
    # startup. A single old trace or a repeated timestamp cannot pass.
    for name in ("g2_bench_run.sh", "g2_bench_monitor.sh"):
        shutil.copyfile(SOURCE/name, s/name)
    write_exe(root/"sleep", ":")
    write_exe(root/"bench-adb", r'''
case "$1" in
    kill-server|start-server) exit 0 ;;
    get-serialno) echo fixture; exit 0 ;;
esac
[ "$1" = -s ] && [ "$2" = fixture ] || exit 90
shift 2
case "$2" in
    *"g2_trace us="*)
        [ "${MODEL:-e3t_zv900}" = e3t_zv900 ] || exit 1
        echo G2
        echo . >> "$FIXTURE/ticks"
        t=$(wc -l < "$FIXTURE/ticks")
        echo "g2_trace us=${FIXED:-$((t*1000000))} mhz=${MHZ:-5658} acquiring=0 fields=0 video=0 vertical=0 samples=4000000 discarded=${DROP:-0}"
        ;;
    *"pidof tgd"*) echo requested ;;
    *"cat /data/tinkerglass/data/analog/analog.status"*) printf 'state=viewing\nfreq_mhz=5658\n' ;;
    *) exec "$FIXTURE/adb" "$@" ;;
esac
''')
    settings = dict(env, ADB=str(root/"bench-adb"), TG_BENCH_ONCE="1",
                    TG_ANALOG_FREQ="5658", REPLY="PIGEON_SENDER_MATCH")
    bench = ("bash", str(s/"g2_bench_run.sh"))
    assert "us=2000000" in run(*bench, **settings)
    run(*bench, MODEL="e3t_zv902", ok=False, **settings)
    monitor = ("bash", str(s/"g2_bench_monitor.sh"))
    for bad in ({"FIXED":"100"}, {"MHZ":"5802"}, {"DROP":"4000000"}):
        run(*monitor, ok=False, **bad, **settings)
    (stage/"cp_volatile.img").write_bytes(b"other")
    run(*live, ok=False, **env)
    run(*cmd, "--verify", ok=False, **env)
    print("G2 offline receiver fixtures passed")
