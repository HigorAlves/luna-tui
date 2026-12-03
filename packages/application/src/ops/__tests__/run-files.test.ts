// A task's files are the ones its rows name, inside its own runs' files or its own evidence.
import { fsPort } from "@hardness/testing/adapters/fs";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { readdir } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { EvidencePack } from "@hardness/contracts";

import type { ArtifactRow } from "@hardness/domain/tasks";
import { RunFiles } from "../run-files.ts";

const RUN = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
let state: string;
let rows: ArtifactRow[];
let media: Array<{ kind: string; label: string; url: string; localPath?: string }>;
let files: RunFiles;

const put = (rel: string, text = "bytes") => {
  const path = join(state, rel);
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, text);
  return path;
};
const row = (path: string, id = "a1") => ({ id, stageRunId: RUN, taskId: "t", kind: "screenshot", path, label: "l", sha256: "", createdAt: new Date() }) as ArtifactRow;
const read = async (id = "a1", task = "t") => {
  const file = await files.artifact(task, id);
  if (!file) return null;
  const text = await file.handle.readFile("utf8");
  await file.handle.close();
  return `${file.name}: ${text}`;
};

beforeEach(() => {
  state = mkdtempSync(join(realpathSync(tmpdir()), "run-files-"));
  rows = [];
  media = [];
  files = new RunFiles({
    stateDir: state,
    fs: fsPort,
    artifactsOf: async (task) => (task === "t" ? rows : []),
    runsOf: async (task) => (task === "t" ? [{ id: RUN }] : [{ id: OTHER }]),
    evidenceShaOf: async (task) => (task === "t" && media.length > 0 ? "abc1234" : null),
    packOf: async (_task, sha) => (sha === "abc1234" ? ({ media } as unknown as EvidencePack) : null),
    runFolders: () => readdir(join(state, "runs")).catch(() => []),
  });
});
afterEach(() => rmSync(state, { recursive: true, force: true }));

describe("an artifact", () => {
  it("is the file its row names: in its run's files, its sub-run's, or relative to its run from before", async () => {
    rows = [row(put(`runs/${RUN}/files/qa/shot.png`)), row(put(`runs/${RUN}-plan-2/files/map.json`), "a2"), row("files/qa/shot.png", "a3")];
    expect([await read(), await read("a2"), await read("a3")]).toEqual(["shot.png: bytes", "map.json: bytes", "shot.png: bytes"]);
  });
  it("is none for an id the task does not have: another task's, or a path", async () => {
    rows = [row(put(`runs/${RUN}/files/x`))];
    for (const id of ["nope", "../a1", `runs/${RUN}/files/x`]) expect(await read(id)).toBeNull();
    expect(await read("a1", "other")).toBeNull();
  });
  it("is never a file elsewhere, whatever its row says", async () => {
    const outside = put("../" + "outside.txt".concat(String(process.pid)), "stolen");
    const paths = [
      outside,
      put("credentials/github.json"),
      put(`runs/${OTHER}/files/theirs.png`),
      put(`runs/${RUN}/secrets/TOKEN`),
      put(`runs/${RUN}/relay/anthropic`),
      put(`runs/${RUN}/in/stage.json`),
      put(`runs/${RUN}/run-log.jsonl`),
      put("evidence/other-task/abc/x.png"),
      `${state}/runs/${RUN}/files/../secrets/TOKEN`,
      "../secrets/TOKEN",
      "/etc/passwd",
    ];
    for (const path of paths) {
      rows = [row(path)];
      expect(await read(), path).toBeNull();
    }
    rmSync(outside);
  });
  it("is never read through a link a container left", async () => {
    const secret = put(`runs/${RUN}/secrets/TOKEN`, "stolen");
    mkdirSync(join(state, "runs", RUN, "files"), { recursive: true });
    symlinkSync(secret, join(state, "runs", RUN, "files", "shot.png"));
    symlinkSync(dirname(secret), join(state, "runs", RUN, "files", "dir"));
    put(`runs/${RUN}/out/files/raw.png`);
    for (const path of ["files/shot.png", "files/dir/TOKEN", "out/files/raw.png"]) {
      rows = [row(join(state, "runs", RUN, path))];
      expect(await read(), path).toBeNull();
    }
    // A sub-run's folder that is a link to another run's.
    put(`runs/${OTHER}/files/theirs.png`);
    symlinkSync(join(state, "runs", OTHER), join(state, "runs", `${RUN}-x`));
    rows = [row(join(state, "runs", `${RUN}-x`, "files", "theirs.png"))];
    expect(await read()).toBeNull();
    // A `files` that is itself a link: to the secrets, or to the whole state.
    symlinkSync(dirname(secret), join(state, "runs", `${RUN}-y`));
    mkdirSync(join(state, "runs", `${RUN}-z`));
    symlinkSync(dirname(secret), join(state, "runs", `${RUN}-z`, "files"));
    rows = [row(join(state, "runs", `${RUN}-z`, "files", "TOKEN"))];
    expect(await read()).toBeNull();
    rows = [row(secret)];
    expect(await read()).toBeNull();
  });
});

describe("evidence", () => {
  it("lists the pack's files by place, never their path, and sends one by it", async () => {
    media = [{ kind: "screenshot", label: "one", url: put("evidence/t/abc1234/one.png") }, { kind: "video", label: "w", url: "https://x/w.mp4" }, { kind: "video", label: "film", url: "https://x/f.mp4", localPath: put("evidence/t/abc1234/film.mp4", "film") }];
    const listed = await files.evidence("t");
    expect(listed).toEqual({
      sha: "abc1234",
      files: [
        { index: 0, kind: "screenshot", name: "one.png", label: "one", href: "/tasks/t/evidence/abc1234/0" },
        { index: 2, kind: "video", name: "film.mp4", label: "film", href: "/tasks/t/evidence/abc1234/2" },
      ],
    });
    expect(JSON.stringify(listed)).not.toContain(state);
    const file = await files.evidenceFile("t", "abc1234", 2);
    expect(await file!.handle.readFile("utf8")).toBe("film");
    await file!.handle.close();
  });
  it("is none for another commit, a place the pack does not have, a task with no pack, or a file elsewhere", async () => {
    media = [{ kind: "screenshot", label: "x", url: put("evidence/other/abc1234/x.png") }, { kind: "screenshot", label: "y", url: "https://x/y.png" }];
    for (const [sha, index] of [["abc1234", 0], ["abc1234", 1], ["abc1234", 9], ["abc1234", -1], ["fffffff", 0]] as const) expect(await files.evidenceFile("t", sha, index)).toBeNull();
    expect(await files.evidence("other")).toBeNull();
  });
});
