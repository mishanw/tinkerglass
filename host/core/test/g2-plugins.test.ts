// SPDX-License-Identifier: AGPL-3.0-or-later
import { ccSanitized, hostC } from "../../testing.ts";
import { genHeader } from "../../cli/src/gen.ts";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { test } from "node:test";
import { device } from "../src/contract.ts";
import { keyScript } from "../src/input.ts";
import { supportsFirmware, supportsPlatform, validateManifest } from "../src/mod/manifest.ts";

const root = resolve(import.meta.dirname, "../../..");
function manifest(id: string) {
  const dir = join(root, "mods", id);
  return validateManifest(JSON.parse(readFileSync(join(dir, "mod.json"), "utf8")), dir, "zv900");
}

test("G2 candidates have explicit firmware bounds and new ports require opt-in", () => {
  for (const id of ["sounds","osd_fonts","background","network","themes","screencast","overlap"]) {
    const m = manifest(id);
    assert.ok(supportsFirmware(m,"zv900","01.15.0000"), id);
    assert.equal(supportsFirmware(m,"zv900","01.12.0000"), !["themes","screencast","overlap"].includes(id), id);
    for (const version of ["01.14.0000","01.16.0000"]) assert.ok(!supportsFirmware(m,"zv900", version), id);
    if (["themes","screencast","overlap"].includes(id)) {
      assert.equal(m.default, false);
      assert.ok(!supportsPlatform(m,"zv902"));
    }
  }
});

test("G2 scripts find the named pad even when event7 belongs to the wheel", () => {
  const run = (nodes: number[], key: "OK" | "LEFT" | "BACK") => {
    const dir = mkdtempSync(join(tmpdir(), "tg-pad-"));
    try {
      const input = (num: number, name: string) => {
        const path = join(dir, "event" + num, "device");
        mkdirSync(path, {recursive: true});
        writeFileSync(join(path, "name"), name + "\n");
      };
      if (!nodes.includes(7)) input(7, "wheel_keys");
      for (const n of nodes) input(n, "cyttsp5_mt");
      const command = keyScript(key, "tap", 40, "zv900").replaceAll(device.keys_g2.touch.sysfs, '"$ROOT"');
      const result = spawnSync("sh", ["-c", 'sendevent() { echo "$@"; }; sleep() { :; }; ' + command],
        { env: { ROOT: dir }, encoding: "utf8" });
      if (nodes.length !== 1) {
        assert.equal(result.status, 1);
        assert.equal(result.stdout, "");
        return;
      }
      assert.equal(result.status, 0, result.stderr);
      const events = result.stdout.trim().split("\n");
      assert.ok(events.every(e => e.startsWith(device.paths.input_dir + "/event" + nodes[0] + " ")));
      assert.equal(events.filter(e => e.endsWith(" 3 57 -1")).length, key === "BACK" ? 2 : 1);
      if (key === "LEFT") assert.ok(events.some(e => e.endsWith(" 3 53 198")));
      assert.ok(events.at(-1)?.endsWith(" 0 0 0"));
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  };
  for (const n of [4, 7, 11]) for (const key of ["OK", "LEFT", "BACK"] as const) run([n], key);
  run([], "BACK");
  run([4, 8], "LEFT");
});

hostC.test("host G2 input drives the production console decoder and recovers after a dropped frame", () => {
  const dir = mkdtempSync(join(tmpdir(), "tg-pad-replay-"));
  try {
    const header = join(dir, "tg_contract.h"), bin = join(dir, "replay");
    writeFileSync(header, genHeader("zv900"));
    ccSanitized(bin, join(root, "device/lib/ui/test/g2_replay.c"),
      ["-std=gnu11", "-Wall", "-Wextra", "-Werror", "-I", join(root, "device/sdk"), "-include", header]);
    const pad = join(dir, "event4/device");
    mkdirSync(pad, {recursive: true});
    writeFileSync(join(pad, "name"), "cyttsp5_mt\n");
    const keys = ["DOWN", "UP", "LEFT", "RIGHT", "OK", "BACK", "BACK", "OK"] as const;
    const script = keys.map(k => keyScript(k, "tap", 50, "zv900")).join(" && ")
      .replaceAll(device.keys_g2.touch.sysfs, '"$ROOT"');
    const events = execFileSync("sh", ["-c", 'sendevent() { shift; echo "$@"; }; sleep() { :; }; ' + script],
      { env: { ROOT: dir }, encoding: "utf8" });
    const dropped = "3 47 0\n3 57 1\n3 53 400\n3 54 200\n0 0 0\n0 3 0\n3 57 -1\n0 0 0\n";
    const result = execFileSync(bin, [], { input: dropped + events, encoding: "utf8" });
    assert.deepEqual(result.trim().split("\n"), keys);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

for (const [id, src] of [["themes", "g2_palette"], ["screencast", "g2_cast"]]) {
  hostC.test("G2 " + id + " exercises production callbacks with local fixtures", () => {
    const dir = mkdtempSync(join(tmpdir(), "tg-plugin-"));
    try {
      const bin = join(dir, "test"), header = join(dir, "tg_contract.h");
      writeFileSync(header, genHeader("zv900"));
      ccSanitized(bin, join(root, "mods", id, "test", src + ".c"),
        ["-std=gnu11", "-Wall", "-Wextra", "-Werror", "-I", dir, "-I", join(root, "device/sdk"), "-pthread"]);
      if (id === "themes") {
        execFileSync(bin, [], {cwd:dir});
        return;
      }
      const net = join(dir, "network");
      writeFileSync(net, '#!/bin/sh\n[ "$1" = status ] && [ "$TG_MOD_ID" = network ] || exit 1\nprintf "%s\\n" "$FIXTURE"\n', {mode:0o700});
      const up = "state=up\ninterface=wlan0\naddress=192.0.2.1\npid=91\nstart=53";
      for (const fixture of ["state=down", up.replace("start=53",""), up.replace("192.0.2.1","0.0.0.0"), up]) {
        execFileSync(bin, [fixture === up ? "1" : "0"],
          {cwd:dir, env:{TG_NETWORK_BIN:net, FIXTURE:fixture}});
      }
    } finally {
      rmSync(dir, {recursive:true, force:true});
    }
  });
}

hostC.test("G2 OverLap draws cards, yields to another writer and handles moves", () => {
  const dir = mkdtempSync(join(tmpdir(), "tg-laps-"));
  try {
    const mod = join(root, "mods/overlap");
    mkdirSync(join(dir, "test/out"), {recursive:true});
    symlinkSync(join(mod, "assets"), join(dir, "assets"));
    writeFileSync(join(dir, "tg_contract.h"), genHeader("zv900"));
    for (const src of ["test_host", "g2_overlay"]) {
      const bin = join(dir, src);
      const deps = src === "test_host" ? ["olp","look","canvas","widget","layout"].map(s => join(mod,"src",s+".c")) : [];
      ccSanitized(bin, join(mod, "test", src+".c"),
        ["-std=gnu11","-Wall","-Wextra","-Werror","-I", dir,"-I",join(root,"device/sdk"), ...deps]);
      execFileSync(bin, [], {cwd:dir});
    }
  } finally {
    rmSync(dir, {recursive:true, force:true});
  }
});
