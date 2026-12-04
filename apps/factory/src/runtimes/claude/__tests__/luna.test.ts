import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { RunEvent, StageInput } from "@hardness/contracts";

import { type LunaToolsOptions, lunaHandlers } from "../../../core/tools/luna-tools.ts";
import { lunaServer } from "../luna.ts";

/** Calls a tool on the in-process server the way the SDK would, returning the parsed text. */
async function call(server: ReturnType<typeof lunaServer>, name: string, args: Record<string, unknown>): Promise<unknown> {
  const instance = server.instance as unknown as { _registeredTools?: Record<string, { handler: (a: unknown, extra: unknown) => Promise<{ content: Array<{ text: string }> }> }> };
  const tool = instance._registeredTools?.[name];
  if (!tool) throw new Error(`no tool ${name}: ${Object.keys(instance._registeredTools ?? {}).join(",")}`);
  const result = await tool.handler(args, {});
  const text = result.content[0]!.text;
  try {
    return JSON.parse(text);
  } catch {
    return text;
  }
}

describe("luna tools", () => {
  const setup = (over: Partial<LunaToolsOptions> = {}) => {
    const dir = mkdtempSync(join(tmpdir(), "luna-"));
    const events: RunEvent[] = [];
    const luna = lunaHandlers({ ledgerPath: join(dir, "ledger.json"), decisions: [], emit: (e) => events.push(e), ...over });
    return { dir, events, ...luna, server: lunaServer(luna.call) };
  };

  it("serves the five tools under the luna name", () => {
    const { server } = setup();
    expect(server.name).toBe("luna");
    expect(server.type).toBe("sdk");
  });

  it("registers only the tools it is asked to serve, and delegate when it delegates", () => {
    const { call } = setup();
    const names = (server: ReturnType<typeof lunaServer>) => Object.keys((server.instance as unknown as { _registeredTools: Record<string, unknown> })._registeredTools).sort();
    expect(names(lunaServer(call, null, ["step", "decision_get"]))).toEqual(["decision_get", "step"]);
    expect(names(lunaServer(call, null, []))).toEqual([]);
    expect(names(lunaServer(call, { description: "d", input: {} } as never, ["step"]))).toEqual(["delegate", "step"]);
    expect(names(lunaServer(call))).toContain("card_search");
  });

  it("keeps the slice ledger: init once, set by id, list, persisted to disk after every change", async () => {
    const { dir, server, state, events } = setup();
    expect(await call(server, "slice_init", { slices: [{ id: 1, title: "a", estLoc: 10 }, { id: 2, title: "b" }] })).toMatchObject({ schema: 1, slices: [{ id: 1, status: "pending", estLoc: 10 }, { id: 2, status: "pending", estLoc: null }] });
    expect(await call(server, "slice_init", { slices: [{ id: 9, title: "z" }] })).toMatchObject({ error: expect.stringContaining("already exists") });
    expect(await call(server, "slice_set", { id: 1, status: "red" })).toMatchObject({ error: expect.stringContaining("note") });
    expect(await call(server, "slice_set", { id: 1, status: "red", note: "AssertionError: expected 1 to be 2" })).toMatchObject({ id: 1, status: "red", check: { verdict: "skipped" } });
    expect(await call(server, "slice_set", { id: 1, status: "committed", commit: "abc", actualLoc: 12 })).toMatchObject({ status: "committed", commit: "abc", actualLoc: 12 });
    expect(await call(server, "slice_set", { id: 3, status: "green" })).toMatchObject({ error: expect.stringContaining("no slice 3") });
    expect(await call(server, "slice_list", {})).toEqual(state.ledger);
    expect(JSON.parse(readFileSync(join(dir, "ledger.json"), "utf8"))).toEqual(state.ledger);
    expect(events.map((e) => e.kind)).toEqual(["ledger.init", "slice.red", "slice.committed"]);
  });

  it("starts from a ledger the machine passed in", async () => {
    const ledger = { schema: 1 as const, slices: [{ id: 1, title: "a", status: "committed" as const, commit: "x" }] };
    const { server } = setup({ ledger });
    expect(await call(server, "slice_list", {})).toEqual(ledger);
  });

  it("emits steps as events", async () => {
    const { server, events } = setup();
    expect(await call(server, "step", { label: "writing failing test", n: 2, of: 5 })).toBe("ok");
    expect(events).toEqual([{ kind: "step", payload: { label: "writing failing test", n: 2, of: 5 } }]);
  });

  it("answers decision_get from the stage input's decisions", async () => {
    const decisions: StageInput["decisions"] = [
      { at: "triage", decision: "answered", reason: null, answers: { driver: "playwright" } },
      { at: "awaiting_approval", decision: "approved", reason: "go", answers: {} },
    ];
    const { server } = setup({ decisions });
    expect(await call(server, "decision_get", { key: "driver" })).toEqual([decisions[0]]);
    expect(await call(server, "decision_get", { key: "approved" })).toEqual([decisions[1]]);
    expect(await call(server, "decision_get", { key: "nothing" })).toEqual({ decided: null });
  });

  it("registers one tool per bridged entry, a passthrough for a schema zod cannot read, with a note", async () => {
    const notes: string[] = [];
    const calls: unknown[] = [];
    const bridge = [
      { server: "figma", tool: "get_screenshot", name: "figma_get_screenshot", description: "d", inputSchema: { type: "object", properties: { nodeId: { type: "string" } } } },
      { server: "figma", tool: "odd", name: "figma_odd", description: "d", inputSchema: { type: "nonsense" } },
    ];
    const server = lunaServer(async (tool, args) => (calls.push([tool, args]), { ok: true }), null, [], { tools: bridge, note: (m) => notes.push(m) });
    expect(Object.keys((server.instance as unknown as { _registeredTools: Record<string, unknown> })._registeredTools).sort()).toEqual(["figma_get_screenshot", "figma_odd"]);
    expect(await call(server, "figma_get_screenshot", { nodeId: "1:2" })).toEqual({ ok: true });
    expect(await call(server, "figma_odd", { arguments: { anything: 1 } })).toEqual({ ok: true });
    expect(calls).toEqual([["figma_get_screenshot", { nodeId: "1:2" }], ["figma_odd", { anything: 1 }]]);
    expect(notes).toEqual([expect.stringContaining("figma_odd")]);
  });
});
