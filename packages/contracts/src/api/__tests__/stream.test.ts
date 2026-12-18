import { describe, expect, it } from "vitest";

import { STREAM_AREAS, areaOf } from "../stream.ts";

describe("areaOf", () => {
  it("groups a message type by the area a client filters on", () => {
    expect(areaOf("task.updated")).toBe("tasks");
    expect(areaOf("run.ended")).toBe("runs");
    expect(areaOf("budget.alert")).toBe("budgets");
    expect(areaOf("github.prs.all")).toBe("github");
    expect(areaOf("project.changed")).toBe("projects");
  });

  it("has no area for `reset` or a type it does not know, so those always pass the filter", () => {
    expect(areaOf("reset")).toBeNull();
    expect(areaOf("ready")).toBeNull();
    expect(areaOf("nope.changed")).toBeNull();
  });

  it("names the area of each kind of message, so a client that asks for it gets it", () => {
    const expected: Record<string, string> = { "task.event": "tasks", "task.metrics": "metrics", "entity.deleted": "planner", "slack.items": "slack", "jira.changed": "jira", "inbox.changed": "inbox", "notices.changed": "notices", "floor.changed": "floor", "backlog.changed": "backlog", "tickets.changed": "tickets", "compliance.changed": "compliance", "economy.changed": "economy", "repos.changed": "repos", "settings.changed": "settings", "credentials.changed": "credentials", "job.changed": "jobs" };
    for (const [type, area] of Object.entries(expected)) expect(areaOf(type), type).toBe(area);
    for (const area of Object.values(expected)) expect(STREAM_AREAS, area).toContain(area);
  });
});
