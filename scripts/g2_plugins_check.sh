#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Offline only. No ADB, firmware staging, USB, external mod checkouts or device calls.
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:-out/g2-plugins}
mkdir -p "$out"
node --import tsx --test --import=./host/leftovers.ts \
    host/core/test/g2-plugins.test.ts host/core/test/input.test.ts host/core/test/ui.test.ts \
    mods/{background,osd_fonts,sounds,network}/test/*.test.ts
node bin/tg.js dev check --target g2 --firmware 01.15.0000 background network sounds osd_fonts themes screencast overlap
TG_PLATFORM=zv900 node bin/tg.js dev build --only background,network,sounds,osd_fonts,themes,screencast,overlap --experimental --no-cache --out "$out"
node --import tsx --input-type=module - "$out" <<'JS'
import assert from "node:assert/strict";
import {join} from "node:path";
import {readFileSync} from "node:fs";
import {readBundle} from "./host/core/src/bundle.ts";
import {resolveSelection, settingsText, menuText} from "./host/core/src/plan.ts";
const dir = process.argv[2];
const meta = JSON.parse(readFileSync(join(dir, "bundle.json"), "utf8"));
assert.equal(meta.platform, "zv900");
const bundle = await readBundle(readFileSync(join(dir, "tinkerglass-" + meta.version + "-zv900.zip")), "local");
const mods = ["background","network","sounds","osd_fonts","themes","screencast","overlap"];
assert.deepEqual(bundle.meta.mods.map(m=>m.manifest.id).filter(id=>!id.startsWith("core.")).sort(), [...mods].sort());
for (const fw of ["01.12.0000","01.15.0000"]) {
  const chosen = fw === "01.15.0000" ? mods : mods.slice(0,4);
  const result = resolveSelection(bundle, chosen, fw, "zv900");
  const settings = settingsText(result.mods);
  for (const id of chosen) assert.ok(settings.includes("mod\t"+id+"\t"), id);
  assert.match(menuText(result.mods), /^network\.0\t/m);
  if (chosen.includes("overlap")) {
    assert.match(menuText(result.mods), /^screencast\.0\t/m);
    assert.match(menuText(result.mods), /^overlap\.0\t/m);
  }
  console.log("Checked G2 archive and console settings for", fw, chosen.join(", "));
}
assert.throws(() => resolveSelection(bundle,["screencast"],"01.15.0000","zv900"), /requires network/);
for (const fw of ["01.14.0000","01.16.0000"])
  for (const id of mods) assert.throws(() => resolveSelection(bundle, ["screencast","overlap"].includes(id) ? ["network", id] : [id],fw,"zv900"), /not compatible/);
JS
