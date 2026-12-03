import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { slotClient } from "../slot-mailbox.ts";

const setup = (over: { waitMs?: number } = {}) => {
  const dir = join(mkdtempSync(join(tmpdir(), "slots-")), "checks");
  mkdirSync(dir, { recursive: true });
  const client = slotClient({ checksDir: dir, work: "/work", pollMs: 2, waitMs: over.waitMs ?? 2_000 })!;
  const files = (prefix: string) => readdirSync(dir).filter((n) => n.startsWith(prefix));
  /** Plays the machine: answers every request with `answer`. */
  const answerer = (answer: unknown) => {
    const timer = setInterval(() => {
      for (const name of files("slot-request-")) {
        const m = /^slot-request-([0-9a-f]{8})-(\d+)\.json$/.exec(name);
        if (m) writeFileSync(join(dir, `slot-answer-${m[1]}-${m[2]}.json`), JSON.stringify(answer));
      }
    }, 2);
    return () => clearInterval(timer);
  };
  return { dir, client, files, answerer };
};

describe("the factory's run slot client", () => {
  it("is absent without a mailbox", () => {
    expect(slotClient({ checksDir: undefined, work: "/work" })).toBeNull();
  });

  it("asks before a test, build or package command, and gives the slot back when the call ends", async () => {
    const { dir, client, files, answerer } = setup();
    const stop = answerer({ ok: true, waitedMs: 0 });
    await client.before("call-1", "pnpm test");
    stop();
    const request = JSON.parse(readFileSync(join(dir, files("slot-request-")[0]!), "utf8"));
    expect(request).toMatchObject({ n: 1, intent: "test" });
    expect(client.after("call-1", { command: "pnpm test", ok: true, output: "" })).toBeNull();
    const release = JSON.parse(readFileSync(join(dir, files("slot-release-")[0]!), "utf8"));
    expect(release).toMatchObject({ request: 1 });
    expect(release.cancel).toBeUndefined();
  });

  it("asks for nothing before a command that is neither", async () => {
    const { client, files } = setup();
    await client.before("call-1", "git status");
    await client.before("call-2", "ls -la");
    expect(files("slot-request-")).toEqual([]);
    expect(client.after("call-1", { command: "git status", ok: true, output: "" })).toBeNull();
    expect(files("slot-release-")).toEqual([]);
  });

  it("runs the command as today when no answer comes in time, and cancels its request so a late grant is given back", async () => {
    const { dir, client, files } = setup({ waitMs: 30 });
    await client.before("call-1", "pnpm build");
    const release = JSON.parse(readFileSync(join(dir, files("slot-release-")[0]!), "utf8"));
    expect(release).toMatchObject({ request: 1, cancel: true });
    expect(client.after("call-1", { command: "pnpm build", ok: true, output: "" })).toBeNull();
    expect(files("slot-release-")).toHaveLength(1);
  });

  it("reads an answer that is not a grant, or is not JSON, as no slot", async () => {
    for (const answer of [{ ok: false, reason: "no" }, "garbage", { ok: "yes" }]) {
      const { client, files, answerer } = setup({ waitMs: 200 });
      const stop = answerer(answer);
      await client.before("c", "pnpm test");
      stop();
      expect(files("slot-release-").length).toBe(answer && typeof answer === "object" && (answer as { ok: unknown }).ok === false ? 0 : 1);
    }
  });

  it("gives every lease back when the run ends, whatever ended the calls (an interruption has no after)", async () => {
    const { dir, client, files, answerer } = setup();
    const stop = answerer({ ok: true, waitedMs: 0 });
    await client.before("call-1", "pnpm test");
    await client.before("call-2", "pnpm build");
    stop();
    client.close();
    expect(files("slot-release-")).toHaveLength(2);
    client.close();
    expect(files("slot-release-")).toHaveLength(2);
    expect(existsSync(dir)).toBe(true);
  });

  it("tells the agent about a memory death without a slot, once, and asks for the retry with a slot", async () => {
    const { client, files, answerer } = setup();
    const note = client.after("call-1", { command: "./scripts/check.sh", ok: false, output: "line\nKilled\n[exit code 137]" });
    expect(note).toMatch(/run it again once/i);
    expect(files("slot-request-")).toEqual([]);
    const stop = answerer({ ok: true, waitedMs: 0 });
    await client.before("call-2", "./scripts/check.sh");
    stop();
    expect(files("slot-request-")).toHaveLength(1);
    expect(client.after("call-2", { command: "./scripts/check.sh", ok: false, output: "Killed [exit code 137]" })).toBeNull();
    // Asked again once only: a second death is the agent's to read.
    expect(client.after("call-3", { command: "./scripts/check.sh", ok: false, output: "Killed [exit code 137]" })).toBeNull();
  });

  it("says nothing about a failure that is not a memory death", () => {
    const { client } = setup();
    expect(client.after("c", { command: "./x.sh", ok: false, output: "error: boom [exit code 1]" })).toBeNull();
  });
});
