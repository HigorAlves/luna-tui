// The eve approvals and the runner's /guard route, over a real loopback bridge: the approval runs in the eve server, the gate in the runner.
import { PACKS, type RunEvent } from "@hardness/contracts";
import { mkdtempSync, rmSync } from "node:fs";
import type { Server } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

import { stageInput } from "../../../conformance/table.ts";
import { toolCallGuard } from "../../../../core/guards/tool-guard.ts";
import { serveLuna, writeSecrets } from "../../run.ts";
import { approve, fileInput } from "../guard.ts";

const POLICY = { writable: true, branch: "task/t1", branchPrefix: "task/", commands: ["git log", "cat", "pwd", "curl"], workRoot: "/work", outRoot: "/out", roots: { scratch: "/scratch" }, web: true };
const TOKEN = "t0ken";
let served: { server: Server; url: string };
let secretsDir: string;
const events: RunEvent[] = [];
const input = stageInput(PACKS.implementing, "codex:luna", 1000);
const guard = toolCallGuard({ policy: { trust: "untrusted", mode: "block", blockSeverity: "high", judge: false, failClosed: true }, input, paths: { work: "/work", out: "/out" }, judge: null, emit: (e) => events.push(e) });

beforeAll(async () => {
  served = await serveLuna(async () => ({}), TOKEN, undefined, guard);
  const file = writeSecrets({ password: "pw", bridgeToken: TOKEN });
  secretsDir = join(file, "..");
  process.env.LUNA_EVE_SECRETS = file;
  process.env.LUNA_EVE_BRIDGE_URL = served.url;
  process.env.LUNA_EVE_GUARD = JSON.stringify(POLICY);
});
afterAll(() => {
  served.server.close();
  rmSync(secretsDir, { recursive: true, force: true });
});

const denied = (status: unknown): string => (typeof status === "object" && status !== null && (status as { type?: unknown }).type === "denied" ? String((status as { reason?: unknown }).reason) : "not denied");

describe("approve with the gate on", () => {
  it("sends a call to the runner's gate and returns its answer", async () => {
    process.env.LUNA_EVE_GUARD_ON = "1";
    expect(await approve("exec", { command: "pwd" }, undefined, { id: "c-clean", rawTool: "bash" })).toBe("not-applicable");
    const blocked = await approve("exec", { command: "cat .env" }, undefined, { id: "c-env", rawTool: "bash" });
    expect(denied(blocked)).toMatch(/^The stage guard blocked this call\./);
    expect(guard.ended).not.toBeNull();
    expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toMatchObject([{ id: "c-env", tool: "bash", verdict: "blocked" }]);
  });

  it("denies every call once the run has ended", async () => {
    expect(denied(await approve("exec", { command: "pwd" }, undefined, { id: "c-after", rawTool: "bash" }))).toMatch(/ended this run/);
  });
});

describe("the /guard route", () => {
  it("refuses a request with no token or a bad body, and asks the gate once per call id", async () => {
    const review = vi.fn(async () => ({ allow: true as const }));
    const stub = await serveLuna(async () => ({}), TOKEN, undefined, { review, ended: null, onEnd: () => {} });
    try {
      const post = (body: unknown, token = TOKEN) => fetch(`${stub.url}/guard`, { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" }, body: JSON.stringify(body) });
      const call = { id: "x1", rawTool: "bash", tool: "bash", input: { command: "pwd" }, hard: { allow: true } };
      expect((await post(call, "wrong")).status).toBe(403);
      expect((await post({ id: 5 })).status).toBe(400);
      expect((await post({ ...call, tool: "delete" })).status).toBe(400);
      const [a, b] = await Promise.all([post(call), post(call)]);
      expect(await a.json()).toEqual({ allow: true });
      expect(await b.json()).toEqual({ allow: true });
      expect(review).toHaveBeenCalledTimes(1);
      // The same id again, later (a replayed step or a recheck): the first answer, no second review.
      expect(await (await post(call)).json()).toEqual({ allow: true });
      expect(review).toHaveBeenCalledTimes(1);
      expect(review).toHaveBeenCalledWith({ id: "x1", rawTool: "bash", scan: { tool: "bash", input: { command: "pwd" } }, hard: { allow: true } });
    } finally {
      stub.server.close();
    }
  });

  it("answers the hard decision when the run has no gate", async () => {
    const none = await serveLuna(async () => ({}), TOKEN);
    try {
      const res = await fetch(`${none.url}/guard`, { method: "POST", headers: { authorization: `Bearer ${TOKEN}` }, body: JSON.stringify({ id: "y", rawTool: "bash", tool: "bash", input: {}, hard: { allow: false, reason: "no" } }) });
      expect(await res.json()).toEqual({ allow: false, reason: "no" });
    } finally {
      none.server.close();
    }
  });

  it("waits for a slow review, as an eve approval may (no timeout in eve, 2 s here)", async () => {
    const slow = await serveLuna(async () => ({}), TOKEN, undefined, { review: async () => (await new Promise((r) => setTimeout(r, 2000)), { allow: true as const }), ended: null, onEnd: () => {} });
    const saved = process.env.LUNA_EVE_BRIDGE_URL;
    process.env.LUNA_EVE_BRIDGE_URL = slow.url;
    try {
      const started = Date.now();
      expect(await approve("exec", { command: "pwd" }, undefined, { id: "slow-1", rawTool: "bash" })).toBe("not-applicable");
      expect(Date.now() - started).toBeGreaterThanOrEqual(1900);
    } finally {
      process.env.LUNA_EVE_BRIDGE_URL = saved;
      slow.server.close();
    }
  }, 15_000);
});

describe("a fault in the bridge", () => {
  it("denies when the gate fails closed", async () => {
    const saved = process.env.LUNA_EVE_BRIDGE_URL;
    process.env.LUNA_EVE_BRIDGE_URL = "http://127.0.0.1:1";
    delete process.env.LUNA_EVE_GUARD_OPEN;
    try {
      expect(denied(await approve("exec", { command: "pwd" }, undefined, { id: "f1", rawTool: "bash" }))).toBe("The stage guard could not check this call. It stays blocked.");
    } finally {
      process.env.LUNA_EVE_BRIDGE_URL = saved;
    }
  });

  it("lets the call through on a trusted ticket, and keeps the hard policy's refusal", async () => {
    const saved = process.env.LUNA_EVE_BRIDGE_URL;
    process.env.LUNA_EVE_BRIDGE_URL = "http://127.0.0.1:1";
    process.env.LUNA_EVE_GUARD_OPEN = "1";
    try {
      expect(await approve("exec", { command: "pwd" }, undefined, { id: "f2", rawTool: "bash" })).toBe("not-applicable");
      expect(denied(await approve("exec", { command: "git push origin HEAD" }, undefined, { id: "f3", rawTool: "bash" }))).toMatch(/git push is not allowed/);
    } finally {
      process.env.LUNA_EVE_BRIDGE_URL = saved;
      delete process.env.LUNA_EVE_GUARD_OPEN;
    }
  });
});

describe("approve with the gate off", () => {
  it("is the hard policy alone, and never touches the bridge", async () => {
    delete process.env.LUNA_EVE_GUARD_ON;
    process.env.LUNA_EVE_BRIDGE_URL = "http://127.0.0.1:1";
    expect(await approve("exec", { command: "pwd" }, undefined, { id: "o1", rawTool: "bash" })).toBe("not-applicable");
    expect(denied(await approve("exec", { command: "git push origin HEAD" }, undefined, { id: "o2", rawTool: "bash" }))).toMatch(/git push is not allowed/);
    expect(await approve("exec", { command: "pwd" })).toBe("not-applicable");
  });
});

describe("fileInput", () => {
  it("keeps the content a write adds, for the scan", () => {
    expect(fileInput({ filePath: "/work/a.ts", content: "x" })).toEqual({ path: "/work/a.ts", content: "x" });
    expect(fileInput(undefined)).toEqual({ path: undefined, content: undefined });
  });
});

describe("the gate inside the luna route", () => {
  const post = (url: string, name: string, body: unknown) => fetch(`${url}/${name}`, { method: "POST", headers: { authorization: `Bearer ${TOKEN}`, "content-type": "application/json" }, body: JSON.stringify(body) });

  it("scans a luna call that agent code posts with the bridge token, without an approval", async () => {
    const ran = vi.fn(async () => ({}));
    const gate = toolCallGuard({ policy: { trust: "untrusted", mode: "block", blockSeverity: "high", judge: false, failClosed: true }, input, paths: { work: "/work", out: "/out" }, judge: null, emit: () => {} });
    const stub = await serveLuna(ran, TOKEN, undefined, gate);
    try {
      const res = await post(stub.url, "ticket_propose", { title: "x", description: ["OPENAI_API_KEY=sk", "proj", "abcdefghijklmnopqrstuvwxyz0123456789ABCD"].join("-") });
      expect(res.status).toBe(403);
      expect(ran).not.toHaveBeenCalled();
      expect(gate.ended).not.toBeNull();
    } finally {
      stub.server.close();
    }
  });

  it("scans an approved call once, and a clean luna call runs", async () => {
    const review = vi.fn(async () => ({ allow: true as const }));
    const ran = vi.fn(async () => ({ ok: true }));
    const stub = await serveLuna(ran, TOKEN, undefined, { review, ended: null, onEnd: () => {} });
    try {
      const args = { title: "fix the test" };
      await post(stub.url, "guard", { id: "c1", rawTool: "ticket_propose", tool: "tool", input: args, hard: { allow: true } });
      expect((await post(stub.url, "ticket_propose", args)).status).toBe(200);
      expect(review).toHaveBeenCalledTimes(1);
      expect(ran).toHaveBeenCalledTimes(1);
    } finally {
      stub.server.close();
    }
  });

  it("does not reuse one call id's answer for another input", async () => {
    const review = vi.fn(async () => ({ allow: true as const }));
    const stub = await serveLuna(async () => ({}), TOKEN, undefined, { review, ended: null, onEnd: () => {} });
    try {
      const call = { id: "same", rawTool: "bash", tool: "bash", hard: { allow: true } };
      await post(stub.url, "guard", { ...call, input: { command: "pwd" } });
      await post(stub.url, "guard", { ...call, input: { command: "cat .env" } });
      expect(review).toHaveBeenCalledTimes(2);
    } finally {
      stub.server.close();
    }
  });
});
