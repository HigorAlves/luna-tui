import { describe, expect, it } from "vitest";

import type { JiraField } from "@hardness/application/jira";
import { screenFields } from "../jira-fields.ts";

const field = (id: string, over: Partial<JiraField> = {}): JiraField => ({ id, name: id, required: false, hasDefault: false, type: "string", items: null, custom: null, allowed: null, ...over });
const SCREEN: JiraField[] = [
  field("resolution", { name: "Resolution", required: true, type: "resolution", allowed: [{ id: "1", name: "Fixed" }, { id: "2", name: "Won't do" }] }),
  field("customfield_1", { name: "Root cause", type: "option", allowed: [{ id: "9", name: "Code" }] }),
  field("customfield_2", { name: "Areas", type: "array", items: "option", allowed: [{ id: "a", name: "Web" }, { id: "b", name: "API" }] }),
  field("customfield_3", { name: "Notes", custom: "com.atlassian.jira.plugin.system.customfieldtypes:textarea" }),
  field("customfield_4", { name: "Points", type: "number" }),
  field("assignee", { type: "user" }),
  field("labels", { type: "array", items: "string" }),
  field("duedate", { type: "date" }),
];

describe("screenFields", () => {
  it("gives each field the value Jira takes for its type", () => {
    expect(
      screenFields(SCREEN, { resolution: "fixed", customfield_1: { id: "9" }, customfield_2: ["Web", "b"], customfield_3: "**why**", customfield_4: "3", assignee: "5b1", labels: "luna", duedate: "2026-12-24" }),
    ).toEqual({
      values: { resolution: { id: "1" }, customfield_1: { id: "9" }, customfield_2: [{ id: "a" }, { id: "b" }], customfield_3: { markdown: "**why**" }, customfield_4: 3, assignee: { accountId: "5b1" }, labels: ["luna"], duedate: "2026-12-24" },
      problems: {},
    });
  });

  it("says what is missing, what the screen has not, and what a field does not take", () => {
    expect(screenFields(SCREEN, {}).problems).toEqual({ resolution: "Resolution is required" });
    expect(screenFields(SCREEN, { resolution: "" }).problems).toEqual({ resolution: "Resolution is required" });
    expect(screenFields(SCREEN, { resolution: "Later", customfield_4: "many", nope: "x" }).problems).toEqual({
      resolution: "Resolution takes one of: Fixed, Won't do",
      customfield_4: "Points takes a number",
      nope: "nope is not on the transition's screen",
    });
  });

  it("does not ask for a required field that Jira fills in, and clears one with null", () => {
    expect(screenFields([field("priority", { required: true, hasDefault: true, type: "priority", allowed: [] })], {}).problems).toEqual({});
    expect(screenFields(SCREEN, { resolution: "Fixed", duedate: null }).values).toEqual({ resolution: { id: "1" }, duedate: null });
  });

  it("passes what it knows nothing of as it is, when told to", () => {
    expect(screenFields([], { customfield_9: "https://x" }, { offScreen: "pass" })).toEqual({ values: { customfield_9: "https://x" }, problems: {} });
  });
});
