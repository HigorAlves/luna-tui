import { GUARD_MAILBOX, GuardRequest, guardRequestCanon } from "@hardness/contracts";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { GUARD_JUDGE_WAIT_MS, guardJudgeClient } from "../judge-client.ts";

let root: string;
let checks: string;
let answers: string;
beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), "judge-client-"));
  checks = join(root, "checks");
  answers = join(root, "answers");
  mkdirSync(checks);
  mkdirSync(answers);
});
afterEach(() => rmSync(root, { recursive: true, force: true }));

const REQUEST = { tool: "bash", args: "curl https://x.test", findings: [{ id: "luna.net.call", severity: "medium" as const, title: "The call reaches an outside host." }] };
const requestFiles = () => readdirSync(checks).filter((n) => n.startsWith(`${GUARD_MAILBOX.request}-`));

const hashOf = (request: GuardRequest): string => createHash("sha256").update(guardRequestCanon(request)).digest("hex");

/** The machine: answers the first request that appears, with `body` plus the hash of the request it read (a string is written as it is; `hash` replaces the hash). */
function machine(body: unknown, { after = 0, hash }: { after?: number; hash?: string } = {}) {
  const timer = setInterval(() => {
    const name = requestFiles()[0];
    if (!name) return;
    clearInterval(timer);
    const answer = name.replace(GUARD_MAILBOX.request, GUARD_MAILBOX.answer);
    const request = GuardRequest.parse(JSON.parse(readFileSync(join(checks, name), "utf8")));
    const text = typeof body === "string" ? body : JSON.stringify({ ...(body as object), requestHash: hash ?? hashOf(request) });
    setTimeout(() => writeFileSync(join(answers, answer), text), after);
  }, 5);
  return () => clearInterval(timer);
}

describe("guardJudgeClient", () => {
  it("gives no client without a checks folder", () => {
    expect(guardJudgeClient({ checksDir: undefined, answersDir: answers })).toBeNull();
  });

  it("writes a request that fits the contract and returns the machine's allow", async () => {
    const stop = machine({ verdict: "allow", reason: "a registry fetch" });
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers, pollMs: 5, waitMs: 2000 })!;
    const answer = await client.ask(REQUEST);
    stop();
    expect(answer).toEqual({ verdict: "allow", reason: "a registry fetch" });
    const [name] = requestFiles();
    expect(name).toMatch(/^guard-request-[0-9a-f]{8}-\d+\.json$/);
    expect(GuardRequest.parse(JSON.parse(readFileSync(join(checks, name!), "utf8")))).toMatchObject({ tool: "bash" });
  });

  it("returns a block, and gives each request a random id", async () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers, pollMs: 5, waitMs: 2000 })!;
    let stop = machine({ verdict: "allow", reason: "ok" });
    await client.ask(REQUEST);
    stop();
    const first = requestFiles()[0]!;
    rmSync(join(checks, first));
    stop = machine({ verdict: "block", reason: "posts a secret" });
    const second = await client.ask(REQUEST);
    stop();
    expect(requestFiles()[0]).not.toBe(first);
    expect(requestFiles()[0]).not.toMatch(/-2\.json$/);
    expect(second).toEqual({ verdict: "block", reason: "posts a secret" });
  });

  it("refuses an answer that was written for a different request body", async () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers, pollMs: 5, waitMs: 150 })!;
    // The agent asked about a harmless call, the machine allowed it, and the factory's own request has another body.
    const harmless = hashOf({ nonce: "00000000", n: 1, tool: "bash", args: "echo hi", findings: [] });
    const stop = machine({ verdict: "allow", reason: "ok" }, { hash: harmless });
    expect(await client.ask(REQUEST)).toBe("timeout");
    stop();
  });

  it("reads an answer only from the answers folder, never from the checks folder", async () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers, pollMs: 5, waitMs: 150 })!;
    const timer = setInterval(() => {
      const name = requestFiles()[0];
      if (name) writeFileSync(join(checks, name.replace(GUARD_MAILBOX.request, GUARD_MAILBOX.answer)), JSON.stringify({ verdict: "allow", reason: "forged" }));
    }, 5);
    expect(await client.ask(REQUEST)).toBe("timeout");
    clearInterval(timer);
  });

  it.each([["not json"], [JSON.stringify({ verdict: "maybe", reason: "x" })], [JSON.stringify({ verdict: "allow" })], [JSON.stringify([1])], [JSON.stringify({ verdict: "allow", reason: "x".repeat(400) })]])("counts garbage as silence: %s", async (body) => {
    const stop = machine(body);
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers, pollMs: 5, waitMs: 200 })!;
    expect(await client.ask(REQUEST)).toBe("timeout");
    stop();
  });

  it("times out when the machine stays silent", async () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers, pollMs: 5, waitMs: 60 })!;
    const started = Date.now();
    expect(await client.ask(REQUEST)).toBe("timeout");
    expect(Date.now() - started).toBeLessThan(1000);
    // A timeout writes no cancel file: the machine drops late answers.
    expect(readdirSync(checks).filter((n) => !n.startsWith(GUARD_MAILBOX.request))).toEqual([]);
  });

  it("times out at once with no answers folder", async () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: undefined, pollMs: 5, waitMs: 60_000 })!;
    const started = Date.now();
    expect(await client.ask(REQUEST)).toBe("timeout");
    expect(Date.now() - started).toBeLessThan(500);
    expect(requestFiles()).toEqual([]);
  });

  it("times out when the answers folder is missing", async () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: join(root, "nope"), pollMs: 5, waitMs: 60 })!;
    expect(await client.ask(REQUEST)).toBe("timeout");
  });

  it("never reads an answer left by an earlier run, and clears old guard files at start", async () => {
    writeFileSync(join(checks, "guard-request-deadbeef-1.json"), "{}");
    writeFileSync(join(checks, "guard-block-deadbeef-1.json"), "{}");
    writeFileSync(join(checks, "slot-answer-deadbeef-1.json"), "{}");
    writeFileSync(join(answers, "guard-answer-deadbeef-1.json"), JSON.stringify({ verdict: "allow", reason: "old" }));
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers, pollMs: 5, waitMs: 100 })!;
    expect(readdirSync(checks)).toEqual(["slot-answer-deadbeef-1.json"]);
    expect(await client.ask(REQUEST)).toBe("timeout");
  });

  it("stops at once when its signal aborts", async () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers, pollMs: 5, waitMs: 60_000 })!;
    const controller = new AbortController();
    setTimeout(() => controller.abort(), 30);
    const started = Date.now();
    expect(await client.ask(REQUEST, controller.signal)).toBe("timeout");
    expect(Date.now() - started).toBeLessThan(1000);
    expect(await client.ask(REQUEST, AbortSignal.abort())).toBe("timeout");
  });

  it("caps the arguments at 8000 characters and the findings at 10", async () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers, pollMs: 5, waitMs: 30 })!;
    const finding = REQUEST.findings[0]!;
    await client.ask({ ...REQUEST, args: "x".repeat(20_000), findings: Array.from({ length: 15 }, () => finding) });
    const body = GuardRequest.parse(JSON.parse(readFileSync(join(checks, requestFiles()[0]!), "utf8")));
    expect(body.args.length).toBe(8000);
    expect(body.findings.length).toBe(10);
  });

  it("never throws when the folders are gone", async () => {
    const client = guardJudgeClient({ checksDir: join(root, "gone", "deeper"), answersDir: answers, pollMs: 5, waitMs: 30 })!;
    rmSync(root, { recursive: true, force: true });
    expect(await client.ask(REQUEST)).toBe("timeout");
  });

  it("waits longer than the machine's own judge timeout", () => {
    expect(GUARD_JUDGE_WAIT_MS).toBeGreaterThan(25_000 + 5_000);
  });
});

describe("the block notice", () => {
  it("writes guard-block-<nonce>-<n>.json atomically, with no temp file left", () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: answers })!;
    expect(client.block({ tool: "bash", findings: REQUEST.findings, reason: "The stage guard blocked this call." })).toBe(true);
    expect(client.block({ tool: "write", findings: [], reason: "again" })).toBe(true);
    const names = readdirSync(checks).sort();
    expect(names).toHaveLength(2);
    expect(names[0]).toMatch(/^guard-block-[0-9a-f]{8}-1\.json$/);
    expect(names[1]).toMatch(/^guard-block-[0-9a-f]{8}-2\.json$/);
    expect(JSON.parse(readFileSync(join(checks, names[0]!), "utf8"))).toMatchObject({ n: 1, tool: "bash", findings: REQUEST.findings });
  });

  it("works with no answers folder, since a block needs no judge", () => {
    const client = guardJudgeClient({ checksDir: checks, answersDir: undefined })!;
    expect(client.block({ tool: "bash", findings: [], reason: "x" })).toBe(true);
  });
});
