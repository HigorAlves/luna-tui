import { describe, expect, it } from "vitest";

import { FakePlannerStore } from "@hardness/testing/planner-fakes";
import type { PlannerMessage } from "../entity-messages.ts";
import { Planner } from "../planner.ts";

const ID = "11111111-1111-4111-8111-111111111111";
const TASK = "22222222-2222-4222-8222-222222222222";

function world() {
  const store = new FakePlannerStore();
  const sent: PlannerMessage[] = [];
  const tasks: string[] = [];
  let recurred = 0;
  const planner = new Planner(store, { send: (m) => void sent.push(m), task: async (id) => void tasks.push(id) }, () => recurred++);
  let n = 0;
  const create = (entity: Parameters<Planner["create"]>[0], body: unknown, key = `k${++n}`) => planner.create(entity, body, { key, sent: body });
  return { store, planner, sent, tasks, create, recurred: () => recurred };
}

describe("the planner's entities", () => {
  it("keeps Luna's focus blocks like the other entities, streamed and read by nothing", async () => {
    const w = world();
    const made = await w.create("focus_block", { day: "2026-12-02", startMinute: 540, minutes: 90 });
    expect(made).toMatchObject({ day: "2026-12-02", startMinute: 540, minutes: 90, taskId: null });
    expect(w.sent).toContainEqual(expect.objectContaining({ type: "entity.updated", entity: "focus_block", id: made.id }));
    expect((await w.planner.edit("focus_block", made.id, { minutes: 30 }, made.seq)).minutes).toBe(30);
    for (const bad of [{ day: "today", startMinute: 0, minutes: 30 }, { day: "2026-12-02", startMinute: 1440, minutes: 30 }, { day: "2026-12-02", startMinute: 0, minutes: 0 }, { day: "2026-12-02", startMinute: 0, minutes: 30, nope: 1 }]) await expect(w.create("focus_block", bad)).rejects.toThrow();
    await w.planner.remove("focus_block", made.id);
    expect((await w.planner.list("focus_block")).items).toEqual([]);
  });

  it("keeps Luna's card order of a column like the other entities, replaces its ids on an edit, and checks the project it names", async () => {
    const w = world();
    const A = "33333333-3333-4333-8333-333333333333";
    const made = await w.create("board_order", { column: "Build", ids: [ID, TASK] });
    expect(made).toMatchObject({ projectId: null, column: "Build", ids: [ID, TASK] });
    expect(w.sent).toContainEqual(expect.objectContaining({ type: "entity.updated", entity: "board_order", id: made.id }));
    expect((await w.planner.edit("board_order", made.id, { ids: [TASK] }, made.seq)).ids).toEqual([TASK]);
    await expect(w.planner.edit("board_order", made.id, { ids: [TASK, TASK] }, made.seq + 1)).rejects.toThrow();
    await expect(w.create("board_order", { projectId: A, column: "Build", ids: [] })).rejects.toMatchObject({ code: "unknown_project" });
    await w.planner.remove("board_order", made.id);
    expect(w.sent).toContainEqual(expect.objectContaining({ type: "entity.deleted", entity: "board_order", id: made.id }));
  });

  it("keeps a project's client data as given, up to 16 KB, and reads none of it", async () => {
    const w = world();
    const made = await w.create("project", { id: ID, name: "Luna", prefix: "LUNA", client: { engine: "claude:opus", maxRuns: 2, recipe: "builtin.review" } });
    expect(made.client).toEqual({ engine: "claude:opus", maxRuns: 2, recipe: "builtin.review" });
    expect((await w.planner.edit("project", ID, { client: null }, made.seq)).client).toBeNull();
    await expect(w.create("project", { name: "Big", prefix: "BIG", client: { blob: "x".repeat(17_000) } })).rejects.toThrow(/16 KB/);
    // Counted in bytes: 6,000 three-byte characters are 18,000 bytes, though only 6,000 characters.
    await expect(w.create("project", { name: "Wide", prefix: "WIDE", client: { blob: "€".repeat(6_000) } })).rejects.toThrow(/16 KB/);
  });

  it("fills what a create leaves out, takes a client's id, and tells the stream", async () => {
    const w = world();
    const made = await w.create("project", { id: ID, name: "Luna", prefix: "luna" });
    expect(made).toEqual({ id: ID, seq: 1, name: "Luna", prefix: "LUNA", hue: 0, repo: null, recipeId: null, active: true, archived: false, budgetUsd: null, client: null });
    expect(w.sent).toEqual([{ type: "entity.updated", entity: "project", id: ID, seq: 1, value: made }]);
    expect((await w.create("label", { name: "bug" })).id).toMatch(/^[0-9a-f-]{36}$/);
  });

  it("refuses what is not its field, a bad id, and a budget", async () => {
    const w = world();
    for (const body of [{ name: "x", prefix: "1X" }, { name: "x", prefix: "X", nope: 1 }, { id: "p1", name: "x", prefix: "X" }, { name: "x", prefix: "X", budgetUsd: 5 }, { name: "x", prefix: "X", repo: "/Users/me/app" }]) await expect(w.create("project", body)).rejects.toThrow();
    await w.create("project", { id: ID, name: "Luna", prefix: "LUNA" });
    await expect(w.planner.edit("project", ID, { budgetUsd: null }, 9)).rejects.toMatchObject({ status: 400 });
    await expect(w.create("recurrence", { rule: { kind: "daily" }, startDay: "2026-02-30", templateId: ID })).rejects.toThrow();
  });

  it("edits only what is named, adds no default, and refuses a field that changed since", async () => {
    const w = world();
    const { seq } = await w.create("project", { id: ID, name: "Luna", prefix: "LUNA", hue: 3 });
    const edited = await w.planner.edit("project", ID, { name: "Luna 2" }, seq);
    expect(edited).toMatchObject({ name: "Luna 2", hue: 3, archived: false });
    await expect(w.planner.edit("project", ID, { name: "Other" }, seq)).rejects.toMatchObject({ name: "StaleSeqError", field: "name" });
    // Another field does not conflict.
    expect(await w.planner.edit("project", ID, { hue: 4 }, seq)).toMatchObject({ name: "Luna 2", hue: 4 });
  });

  it("names a day by the day, keeps the focus log append only, and says what a thing names that is not there", async () => {
    const w = world();
    expect(await w.create("day", { id: "2026-12-01" })).toMatchObject({ id: "2026-12-01", plannedAt: null });
    await expect(w.create("day", {})).rejects.toMatchObject({ status: 400 });
    await expect(w.create("day", { id: ID })).rejects.toThrow();
    const focus = await w.create("focus", { taskId: TASK, day: "2026-12-01", seconds: 1500, at: "2026-12-01T10:00:00-03:00" });
    expect(w.tasks).toEqual([TASK]);
    await expect(w.planner.edit("focus", focus.id, { seconds: 1 }, 9)).rejects.toMatchObject({ status: 400 });
    await expect(w.planner.remove("focus", focus.id)).rejects.toMatchObject({ status: 400 });
    await expect(w.create("recurrence", { rule: { kind: "daily" }, startDay: "2026-12-01", templateId: ID })).rejects.toMatchObject({ code: "unknown_template" });
    await expect(w.create("template", { title: "x", labels: [ID] })).rejects.toMatchObject({ code: "unknown_label" });
  });

  it("asks for the copies of a recurrence that was made or changed", async () => {
    const w = world();
    const template = await w.create("template", { title: "Stand-up" });
    const made = await w.create("recurrence", { rule: { kind: "weekly", days: [2] }, startDay: "2026-12-01", templateId: template.id });
    await w.planner.edit("recurrence", made.id, { stoppedAfter: "2026-12-02" }, made.seq);
    expect(w.recurred()).toBe(2);
  });

  it("answers a retry with what the first was answered, and tells the stream once", async () => {
    const w = world();
    const first = await w.create("label", { name: "bug" }, "same");
    expect(await w.create("label", { name: "bug" }, "same")).toEqual(first);
    expect(w.sent).toHaveLength(1);
  });

  it("holds a recipe to the placeholders a recipe has", async () => {
    const w = world();
    await expect(w.create("recipe", { name: "orc", start: "/orc:flow {{task.title}} {{ project.name }}" })).resolves.toBeDefined();
    await expect(w.create("recipe", { name: "orc", start: "{{env.TOKEN}}" })).rejects.toThrow();
  });
});

describe("comments and subtasks", () => {
  it("are a ticket's: made under it, with their author and kind", async () => {
    const w = world();
    const comment = await w.planner.comment(TASK, { body: " hello ", author: "session", name: "Claude", kind: "summary" }, { key: "k", sent: {} });
    expect(comment).toMatchObject({ taskId: TASK, author: "session", name: "Claude", body: "hello", kind: "summary" });
    const subtask = await w.planner.subtask(TASK, { text: "one" }, { key: "k", sent: {} });
    expect(subtask).toMatchObject({ taskId: TASK, text: "one", done: false, order: 1 });
    expect(await w.planner.editSubtask(TASK, subtask.id, { done: true }, subtask.seq)).toMatchObject({ done: true, text: "one" });
    await w.planner.removeChild("comment", TASK, comment.id);
    expect(w.sent.at(-1)).toMatchObject({ type: "entity.deleted", entity: "comment", id: comment.id });
  });
});
