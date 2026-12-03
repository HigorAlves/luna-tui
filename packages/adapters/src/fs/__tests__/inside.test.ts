// What is sent is a regular file inside the folders it may be in, and nothing a name, a link or a swap can make of it.
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { openInside } from "../inside.ts";

let base: string;
let root: string;
let outside: string;
beforeEach(() => {
  base = mkdtempSync(join(realpathSync(tmpdir()), "inside-"));
  root = join(base, "runs", "r1");
  outside = join(base, "outside");
  mkdirSync(join(root, "files", "qa"), { recursive: true });
  mkdirSync(outside);
  writeFileSync(join(root, "files", "qa", "a.png"), "bytes");
  writeFileSync(join(outside, "a.png"), "stolen");
});
afterEach(() => rmSync(base, { recursive: true, force: true }));

const read = async (path: string, roots = ["runs/r1"], opening?: () => Promise<void>, from = base) => {
  const opened = await openInside(path, from, roots, opening);
  if (!opened) return null;
  const text = await opened.handle.readFile("utf8");
  await opened.handle.close();
  return text;
};

describe("openInside", () => {
  it("opens a regular file under one of the roots, with its size", async () => {
    expect(await read(join(root, "files", "qa", "a.png"))).toBe("bytes");
    expect(await read(join(root, "files", "qa", "a.png"), ["nowhere", "runs/r1"])).toBe("bytes");
  });
  it("refuses what is outside: an absolute path, dot-dot, a sibling whose name starts the same, the root itself", async () => {
    mkdirSync(`${root}-2`);
    writeFileSync(join(`${root}-2`, "x"), "stolen");
    for (const path of [join(outside, "a.png"), `${root}/../../outside/a.png`, `${root}/files/../../r1-2/x`, join(`${root}-2`, "x"), root, "files/qa/a.png", "", "/etc/passwd", `${root}/files/qa/a.png\0.txt`]) expect(await read(path)).toBeNull();
  });
  it("refuses a link: the file, a folder on the way, and one that leads back inside", async () => {
    symlinkSync(join(outside, "a.png"), join(root, "files", "link.png"));
    symlinkSync(outside, join(root, "dir"));
    symlinkSync(join(root, "files", "qa", "a.png"), join(root, "files", "back.png"));
    for (const path of [join(root, "files", "link.png"), join(root, "dir", "a.png"), join(root, "files", "back.png")]) expect(await read(path)).toBeNull();
  });
  it("refuses a folder, a FIFO (without waiting on it) and a file that is gone", async () => {
    execFileSync("mkfifo", [join(root, "files", "pipe")]);
    for (const path of [join(root, "files"), join(root, "files", "pipe"), join(root, "files", "gone")]) expect(await read(path)).toBeNull();
  });
  it("takes a base behind a link, and no root that a link makes another folder", async () => {
    symlinkSync(join(base, "runs"), join(base, "state"));
    expect(await read(join(base, "state", "r1", "files", "qa", "a.png"), ["r1"], undefined, join(base, "state"))).toBe("bytes");
    symlinkSync(outside, join(base, "runs", "r3"));
    expect(await read(join(base, "runs", "r3", "a.png"), ["runs/r3"])).toBeNull();
    expect(await read(join(outside, "a.png"), ["runs/r3"])).toBeNull();
  });
  it("refuses a folder swapped for a link between the check and the open", async () => {
    const dir = join(root, "files", "qa");
    const swap = async () => {
      renameSync(dir, `${dir}-was`);
      symlinkSync(outside, dir);
    };
    expect(await read(join(dir, "a.png"), ["runs/r1"], swap)).toBeNull();
  });
});
