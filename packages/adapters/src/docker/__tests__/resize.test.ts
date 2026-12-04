import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { runSandbox, sandboxArgs } from "../docker.ts";
import { type RunDeps, type SandboxRun } from "@hardness/application/shared";
import { forgetContainer, recordContainer, resizeContainer, startedHere } from "../resize.ts";

const ok = (stdout = "") => ({ code: 0, stdout, stderr: "" });
const refused = (stderr: string) => ({ code: 1, stdout: "", stderr });

afterEach(() => forgetContainer("c1"));

describe("resizing a container this machine started", () => {
  it("updates cpus, memory and memory-swap by the recorded id, never by the name", async () => {
    recordContainer("c1", "9f8e7d6c5b4a");
    const calls: string[][] = [];
    const result = await resizeContainer("c1", { cpu: 4, memoryGb: 8 }, { exec: async (_c, args) => (calls.push(args), ok()), host: null });
    expect(result).toEqual({ ok: true, size: { cpu: 4, memoryGb: 8 } });
    expect(calls).toEqual([["update", "--cpus", "4", "--memory", "8g", "--memory-swap", "8g", "9f8e7d6c5b4a"]]);
  });

  it("holds the size to what the host has, as a container's own start does", async () => {
    recordContainer("c1", "9f8e7d6c5b4a");
    const calls: string[][] = [];
    const result = await resizeContainer("c1", { cpu: 16, memoryGb: 64 }, { exec: async (_c, args) => (calls.push(args), ok()), host: { cpus: 8, memoryGb: 12 } });
    expect(result).toMatchObject({ ok: true, size: { cpu: 7, memoryGb: 10 } });
    expect(calls[0]).toEqual(["update", "--cpus", "7", "--memory", "10g", "--memory-swap", "10g", "9f8e7d6c5b4a"]);
  });

  it("touches nothing it did not start", async () => {
    const calls: string[][] = [];
    const result = await resizeContainer("somebody-elses", { cpu: 2, memoryGb: 2 }, { exec: async (_c, args) => (calls.push(args), ok()), host: null });
    expect(result).toEqual({ ok: false, reason: "not a container this machine started" });
    expect(calls).toEqual([]);
  });

  it("answers a refusal (lowering below what is in use) with a reason, and never throws", async () => {
    recordContainer("c1", "9f8e7d6c5b4a");
    const result = await resizeContainer("c1", { cpu: 1, memoryGb: 2 }, { exec: async () => refused("Memory limit should be larger than already in use"), host: null });
    expect(result).toEqual({ ok: false, reason: "Memory limit should be larger than already in use" });
    const thrown = await resizeContainer("c1", { cpu: 1, memoryGb: 2 }, { exec: async () => Promise.reject(new Error("no daemon")), host: null });
    expect(thrown).toEqual({ ok: false, reason: "no daemon" });
  });

  it("records a started container's id from `docker run -d` and forgets it when the run ends", async () => {
    const dir = mkdtempSync(join(tmpdir(), "resize-"));
    const during: boolean[] = [];
    const deps = {
      exec: async (_c: string, args: string[]) => (args[0] === "wait" ? ok("0\n") : ok()),
      execOrThrow: async () => "feedfacefeedface\n",
      startServices: async () => ({ network: null, env: {}, hosts: [], teardown: async () => {} }),
      checkSeccomp: async () => {},
    } as unknown as RunDeps;
    const run = { name: "c1", image: "img", runDir: dir, worktree: dir, writable: true, gitDir: null, input: {}, timeoutMs: 1000, credential: { env: {}, mounts: [] }, labels: {}, user: null, onStarted: () => during.push(startedHere("c1")) } as unknown as SandboxRun;
    await runSandbox(run, deps);
    expect(during).toEqual([true]);
    expect(startedHere("c1")).toBe(false);
  });

  it("starts at the writing size but keeps /tmp the sandbox's size, which no `docker update` can grow", () => {
    const run = { name: "c1", image: "img", runDir: "/r", worktree: "/w", writable: true, gitDir: null, input: {}, timeoutMs: 1000, credential: { env: {}, mounts: [] }, labels: {}, user: null, limits: { cpu: 1, memoryGb: 2 }, fullSize: { cpu: 4, memoryGb: 12 } } as unknown as SandboxRun;
    const args = sandboxArgs(run, "/r/in", "/r/out");
    expect(args[args.indexOf("--memory") + 1]).toBe("2g");
    expect(args.find((a) => a.startsWith("/tmp:"))).toBe("/tmp:rw,exec,size=2048m");
  });
});
