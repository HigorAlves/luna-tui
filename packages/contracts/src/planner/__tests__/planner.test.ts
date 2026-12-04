import { describe, expect, it } from "vitest";

import { BatchInput, MoveInput, NO_PLAN, NewTaskInput, PLANNER_FIELDS, PLAN_FIELDS, PlanFieldsInput, PlannerSettings, RaiseBudgetInput, RecurrenceRule, SetBudgetInput, StreamEntity, UpdateTaskInput } from "../../index.ts";

const id = "11111111-1111-4111-8111-111111111111";

describe("a ticket's plan fields", () => {
  it("are the contract's, each with what a ticket has without it", () => {
    expect(PLAN_FIELDS).toEqual(["projectId", "labels", "dueAt", "manualPriority", "estimateMinutes", "day", "dayOrder", "startMinute", "order", "recurrenceId", "eventRef", "recipeId"]);
    for (const field of PLAN_FIELDS) expect(NO_PLAN).toHaveProperty(field);
    expect(PlanFieldsInput.parse(Object.fromEntries(PLAN_FIELDS.map((f) => [f, null])))).toBeDefined();
  });
  it("take a day that exists and an instant with a zone", () => {
    for (const day of ["2026-02-30", "2026-13-01", "26-01-01", "2026-1-1"]) expect(PlanFieldsInput.safeParse({ day }).success, day).toBe(false);
    expect(PlanFieldsInput.safeParse({ day: "2028-02-29" }).success).toBe(true);
    expect(PlanFieldsInput.safeParse({ dueAt: "2026-12-01T10:00:00-03:00" }).success).toBe(true);
    expect(PlanFieldsInput.safeParse({ dueAt: "2026-12-01" }).success).toBe(false);
  });
  it("are optional on a new ticket, whose older bodies still parse as they did", () => {
    expect(NewTaskInput.parse({ title: "x" })).toEqual({ title: "x" });
    expect(NewTaskInput.parse({ title: "x", id, repo: "github.com/acme/app", day: "2026-12-01" })).toMatchObject({ id, repo: "github.com/acme/app" });
    for (const repo of ["acme/app", "/Users/me/app", "github.com/acme", "github.com/acme/app/extra"]) expect(NewTaskInput.safeParse({ title: "x", repo }).success, repo).toBe(false);
    expect(UpdateTaskInput.parse({ title: "x" })).toEqual({ title: "x" });
  });
});

describe("the planner's bodies", () => {
  it("know the recurrence's rules", () => {
    for (const rule of [{ kind: "daily" }, { kind: "weekdays" }, { kind: "weekly", days: [1, 7] }, { kind: "everyNDays", n: 3 }, { kind: "monthly", day: 31 }]) expect(RecurrenceRule.safeParse(rule).success).toBe(true);
    for (const rule of [{ kind: "weekly", days: [] }, { kind: "weekly", days: [0] }, { kind: "everyNDays", n: 0 }, { kind: "monthly", day: 32 }, { kind: "yearly" }, { kind: "daily", n: 2 }]) expect(RecurrenceRule.safeParse(rule).success).toBe(false);
  });
  it("store a view's filter without reading it, up to a size", () => {
    expect(PLANNER_FIELDS.view.parse({ name: "Mine", filter: { any: ["thing"] } })).toEqual({ name: "Mine", filter: { any: ["thing"] }, options: {} });
    expect(PLANNER_FIELDS.view.safeParse({ name: "Mine", filter: { big: "x".repeat(70_000) } }).success).toBe(false);
  });
  it("hold a board order to a column, a project or none, and up to 2000 unique ids", () => {
    const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
    expect(PLANNER_FIELDS.board_order.parse({ column: "Build", ids: [id(1), id(2)] })).toEqual({ projectId: null, column: "Build", ids: [id(1), id(2)] });
    expect(PLANNER_FIELDS.board_order.safeParse({ projectId: id(9), column: "Done", ids: [] }).success).toBe(true);
    expect(PLANNER_FIELDS.board_order.safeParse({ column: "Ship", ids: Array.from({ length: 2000 }, (_, n) => id(n)) }).success).toBe(true);
    for (const bad of [{ column: "Approved", ids: [] }, { column: "Build" }, { column: "Build", ids: ["x"] }, { column: "Build", ids: [id(1), id(1)] }, { column: "Build", ids: Array.from({ length: 2001 }, (_, n) => id(n)) }, { projectId: "p", column: "Build", ids: [] }, { column: "Build", ids: [], nope: 1 }]) expect(PLANNER_FIELDS.board_order.safeParse(bad).success).toBe(false);
  });
  it("hold settings to a zone that exists, and fill the rest", () => {
    expect(PlannerSettings.parse({ timeZone: "America/Sao_Paulo" })).toMatchObject({ rollover: true, rollLimitDays: 14, workdayMinutes: 360 });
    expect(PlannerSettings.safeParse({ timeZone: "Mars/Olympus" }).success).toBe(false);
  });
  it("name every entity of the stream", () => {
    expect(StreamEntity.options).toEqual(["project", "label", "template", "recurrence", "view", "day", "focus", "focus_block", "board_order", "recipe", "comment", "subtask"]);
  });
});

describe("the board's bodies", () => {
  it("take 1 to 50 rows, each with a ref and a key of its own", () => {
    const row = { ref: "a", idempotencyKey: "k", title: "x" };
    expect(BatchInput.safeParse({ tickets: [row] }).success).toBe(true);
    for (const tickets of [[], [{ ...row, idempotencyKey: "" }], [{ ref: "a", title: "x" }], Array(51).fill(row)]) expect(BatchInput.safeParse({ tickets }).success).toBe(false);
  });
  it("take a move's column by name, and no field it does not know", () => {
    expect(MoveInput.safeParse({ to: "Build", confirm: true }).success).toBe(true);
    for (const field of ["gate", "reason", "approver"]) expect(MoveInput.safeParse({ to: "Build", [field]: "x" }).success, field).toBe(false);
    expect(MoveInput.safeParse({ to: "Build", state: "closed" }).success).toBe(false);
  });
  it("never take a negative or an endless budget", () => {
    for (const limitUsd of [-1, Number.POSITIVE_INFINITY, "5"]) {
      expect(SetBudgetInput.safeParse({ limitUsd }).success).toBe(false);
      expect(RaiseBudgetInput.safeParse({ limitUsd }).success).toBe(false);
    }
    expect(SetBudgetInput.parse({ limitUsd: null })).toEqual({ limitUsd: null });
  });
});
