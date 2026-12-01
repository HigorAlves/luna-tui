// Slack text is cleared 30 days after an item is done, wherever it is. Files in a temporary folder, a fake for the tables.
import { mkdir, mkdtemp, readFile, readdir, stat, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import type { DecisionRecord } from "@hardness/contracts";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { ConversationTruth } from "./conversation-truth.ts";
import { DecisionLog } from "./decision-log.ts";
import { SlackRetention, type SlackRetentionStore } from "./slack-retention.ts";

const NOW = new Date("2026-12-01T12:00:00Z");
const DAY = 86_400_000;
const ago = (days: number): Date => new Date(NOW.getTime() - days * DAY);
const SECRET = "the secret launch is on friday";
let dir: string;
beforeEach(async () => void (dir = await mkdtemp(join(tmpdir(), "retention-"))));
afterEach(() => vi.restoreAllMocks());

const record = (id: string, at: Date, over: Partial<DecisionRecord> = {}): DecisionRecord => ({
  schema: 1, id, pack: "conversation_assess", engine: "claude:haiku", model: "m", at: at.toISOString(), client: null, traceId: null, verdicts: {}, overall: "proceed", answer: { kind: { choice: "bug", confidence: 0.9 } },
  context: { conversation: { channel: "eng", private: false, thread: [`marta: ${SECRET}`], latest: SECRET, author: { profile: "member", title: null }, candidates: [{ slot: 1, kind: "open", title: SECRET, summary: SECRET }] } }, ...over,
});

function world(rows: { due?: Array<{ id: string; records: string[] }>; kept?: Array<{ id: string; records: string[] }> } = {}) {
  const log = new DecisionLog({ stateDir: dir });
  const order: string[] = [];
  const store: SlackRetentionStore = {
    due: async (cutoff) => (order.push(`due ${cutoff.toISOString()}`), rows.due ?? []),
    kept: async () => rows.kept ?? [],
    clearDrafts: async () => (order.push("drafts"), 1),
    clearCards: async (ids) => (order.push(`cards ${ids.join(",")}`), 1),
    deleteItems: async (ids) => (order.push(`items ${ids.join(",")}`), ids.length),
    pruneRuns: async () => 0,
  };
  return { log, store, order, retention: new SlackRetention({ store, decisions: log, stateDir: dir, now: () => NOW }) };
}
const truthDir = () => join(dir, "ground-truth", "conversation");
/** A truth file as the machine writes it when a draft goes out edited. */
async function truth(thread: string, at: Date, isPrivate = false): Promise<void> {
  await new ConversationTruth(dir, null, () => at).outcome({ thread, draft: `d-${thread}`, outcome: "edited", machine: SECRET, person: `${SECRET}!`, records: { assess: "r" }, private: isPrivate });
}
/** Every byte under the state folder. */
async function everything(at = dir): Promise<string> {
  const out: string[] = [];
  for (const entry of await readdir(at, { withFileTypes: true })) out.push(entry.isDirectory() ? await everything(join(at, entry.name)) : await readFile(join(at, entry.name), "utf8"));
  return out.join("\n");
}

describe("30 days after an item is done", () => {
  it("its text is gone from the truth files, the decision records and the failed runs, and the tables are cleared before the item goes", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: ["a1", "l1"] }] });
    await truth("T1:C1:17.5", ago(40));
    await w.log.append(record("a1", ago(40)));
    await w.log.append(record("l1", ago(40), { pack: "conversation_relation" }));
    const run = join(dir, "slack-triage", "2026-10-20T10-00-00-000Z");
    await mkdir(run, { recursive: true });
    await writeFile(join(run, "stage.json"), SECRET);
    expect(await w.retention.run()).toMatchObject({ items: 1, drafts: 1, cards: 1, truthFiles: 1, records: 2, runs: 1 });
    expect(await everything()).not.toContain("secret launch");
    expect(w.order).toEqual([`due ${ago(30).toISOString()}`, "drafts", "cards T1:C1:17.5", "items T1:C1:17.5"]);
  });

  it("what is no text stays: the outcome, the size of the change, the record ids, the answer, the truth", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: ["a1"] }] });
    await truth("T1:C1:17.5", ago(40));
    await w.log.append(record("a1", ago(40)));
    await w.log.setTruth("conversation_assess", "a1", { label: { kind: { choice: "bug" } }, source: "person", kind: "person", at: ago(39).toISOString() });
    await w.retention.run();
    const [file] = await readdir(truthDir());
    const body = JSON.parse(await readFile(join(truthDir(), file!), "utf8"));
    expect(body).toMatchObject({ thread: "T1:C1:17.5", outcome: "edited", records: { assess: "r" }, lineDifference: 0, cleared: NOW.toISOString() });
    expect([body.machine, body.person]).toEqual([undefined, undefined]);
    expect((await stat(join(truthDir(), file!))).mode & 0o777).toBe(0o600);
    const kept = (await w.log.read("conversation_assess", "a1"))!;
    // `private`: the mark that keeps a record with no text out of the eval cases.
    expect([kept.private, kept.answer.kind, kept.truth?.label]).toEqual([true, { choice: "bug", confidence: 0.9 }, { kind: { choice: "bug" } }]);
  });

  it("an item that is open, or done for less, keeps its text, however old its records are", async () => {
    const w = world({ kept: [{ id: "T1:C1:17.5", records: ["a1"] }] });
    await truth("T1:C1:17.5", ago(300));
    await w.log.append(record("a1", ago(300)));
    expect(await w.retention.run()).toMatchObject({ truthFiles: 0, records: 0 });
    expect(await everything()).toContain("secret launch");
  });

  it("a file from before several workspaces is its item's by channel and message", async () => {
    const w = world({ kept: [{ id: "T1:C1:17.5", records: [] }] });
    await truth("C1:17.5", ago(300));
    expect((await w.retention.run()).truthFiles).toBe(0);
  });

  it("a record a later assessment replaced, and a file whose item is long gone, go when they are 30 days old", async () => {
    const w = world({ kept: [{ id: "T1:C1:17.5", records: ["new"] }] });
    await w.log.append(record("new", ago(5)));
    await w.log.append(record("replaced", ago(31)));
    await w.log.append(record("recent", ago(29)));
    await truth("T1:C9:99.9", ago(31));
    await truth("T1:C9:88.8", ago(29));
    expect(await w.retention.run()).toMatchObject({ records: 1, truthFiles: 1 });
    expect((await w.log.read("conversation_assess", "replaced"))?.private).toBe(true);
    expect((await w.log.read("conversation_assess", "recent"))?.private).toBeUndefined();
  });

  it("a private thread's file never held text, and is left as it is", async () => {
    const w = world({ due: [{ id: "T1:D1:17.5", records: [] }] });
    await truth("T1:D1:17.5", ago(40), true);
    expect(await everything()).not.toContain("secret launch");
    expect((await w.retention.run()).truthFiles).toBe(0);
  });

  it("another pack's records are not Slack's to clear", async () => {
    const w = world();
    await w.log.append(record("x1", ago(300), { pack: "triage_signals" as never }));
    await w.retention.run();
    expect((await w.log.read("triage_signals" as never, "x1"))?.private).toBeUndefined();
  });

  it("a failed run of the last 30 days stays, whatever the machine's own retention is", async () => {
    const w = world();
    const run = join(dir, "slack-triage", "2026-11-20T10-00-00-000Z");
    await mkdir(run, { recursive: true });
    expect((await w.retention.run()).runs).toBe(0);
  });

  it("runs a second time and changes nothing", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: ["a1"] }] });
    await truth("T1:C1:17.5", ago(40));
    await w.log.append(record("a1", ago(40)));
    await w.retention.run();
    const before = await everything();
    expect(await w.retention.run()).toMatchObject({ truthFiles: 0, records: 0 });
    expect(await everything()).toBe(before);
  });

  it("never follows a link out of the folder", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: [] }] });
    await mkdir(truthDir(), { recursive: true });
    const outside = join(dir, "outside.json");
    const body = JSON.stringify({ thread: "T1:C1:17.5", machine: SECRET, at: ago(40).toISOString() });
    await writeFile(outside, body);
    await symlink(outside, join(truthDir(), "link.json"));
    expect((await w.retention.run()).truthFiles).toBe(0);
    expect(await readFile(outside, "utf8")).toBe(body);
  });
});

describe("a step that fails", () => {
  it("leaves the item, so the next run clears the rest, and never logs the text", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: ["a1"] }] });
    await truth("T1:C1:17.5", ago(40));
    await w.log.append(record("a1", ago(40)));
    w.store.clearDrafts = async () => Promise.reject(new Error("db down"));
    const said = [vi.spyOn(console, "warn").mockImplementation(() => {}), vi.spyOn(console, "log").mockImplementation(() => {})];
    expect(await w.retention.run()).toMatchObject({ items: 0, truthFiles: 1, records: 1 });
    expect(w.order.some((o) => o.startsWith("items"))).toBe(false);
    expect(said[0]).toHaveBeenCalled();
    expect(JSON.stringify(said.flatMap((s) => s.mock.calls))).not.toContain("secret");
  });

  it("a truth file that is not readable leaves the others cleared", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: [] }] });
    await truth("T1:C1:17.5", ago(40));
    await writeFile(join(truthDir(), "broken.json"), "{");
    expect((await w.retention.run()).truthFiles).toBe(1);
  });
});
