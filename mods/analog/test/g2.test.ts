// Standalone mock HAL and staging checks. No connected hardware or receiver images needed.
import { test } from "node:test";
import { execFileSync } from "node:child_process";
import { join } from "node:path";
import { rmSync } from "node:fs";
import { tmpDir } from "../../../host/leftovers.ts";

test("G2 pairing notices follow analog mode and preserve other stock warnings", { skip: process.platform === "win32" }, () => {
  const dir = tmpDir("tg-g2-notices-");
  try {
    const bin = join(dir, "notices");
    execFileSync("cc", ["-std=gnu11", "-O2", "-DTG_RECEIVER_LAYOUT=2", "-Idevice/sdk",
      "mods/analog/test/g2_notice_test.c", "-ldl", "-o", bin]);
    execFileSync(bin);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("G2 queue, display pattern, acquisition and phase conversion", { skip: process.arch !== "arm64" || process.platform === "win32" }, () => {
  const dir = tmpDir("tg-g2-frame-");
  try {
    const bin = join(dir, "g2_display_test");
    execFileSync("cc", ["-std=gnu11", "-O2", "-Idevice/sdk", "mods/analog/test/g2_display_test.c", "-o", bin, "-lm", "-lpthread", "-ldl"]);
    execFileSync(bin);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("G2 rejects wrong receiver images, processes and stage receipts", { skip: process.platform === "win32" }, () => {
  execFileSync("python3", ["-I", "mods/analog/test/g2_receiver_test.py"]);
});

test("G2 scan finds clean and clipped R1 video without a power estimate", { skip: process.platform === "win32" }, () => {
  const dir = tmpDir("tg-g2-scan-");
  try {
    const bin = join(dir, "scan");
    execFileSync("cc", ["-std=gnu11", "-O2", "-ffp-contract=off", "mods/analog/test/g2_scan_test.c", "-o", bin, "-lm"]);
    execFileSync(bin, [join(dir, "scan.txt")]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
