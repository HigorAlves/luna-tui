import { describe, expect, it } from "vitest";

import { slackItemId, slackRef, rootTsOf } from "../slack-ref.ts";

describe("slackRef", () => {
  it("reads the workspace, the channel and the root of an item id", () => {
    expect(slackRef("T1:C1:17.5")).toEqual({ workspace: "T1", channel: "C1", root: "17.5" });
  });
  it("reads an old-form id, which names no workspace", () => {
    expect(slackRef("C1:17.5")).toEqual({ workspace: null, channel: "C1", root: "17.5" });
  });
  it("reads a reaction's id with and without a workspace", () => {
    expect(slackRef("C1:17.5:reaction")).toEqual({ workspace: null, channel: "C1", root: "17.5" });
    expect(slackRef("T1:C1:17.5:reaction")).toEqual({ workspace: "T1", channel: "C1", root: "17.5" });
  });
  it("answers null for anything else", () => {
    for (const id of ["", "C1", "a:b:c:d", "T1:C1:17.5:x", ":C1:17.5", "T1::17.5"]) expect(slackRef(id)).toBeNull();
  });
});

describe("slackItemId", () => {
  it("keeps the same channel and message apart on two workspaces", () => {
    expect(slackItemId("T1", "C1", "17.5")).toBe("T1:C1:17.5");
    expect(slackItemId("T2", "C1", "17.5")).not.toBe(slackItemId("T1", "C1", "17.5"));
  });
  it("is the old form with no workspace", () => {
    expect(slackItemId(null, "C1", "17.5")).toBe("C1:17.5");
    expect(slackItemId(null, "C1", "17.5", "reaction")).toBe("C1:17.5:reaction");
  });
});

describe("rootTsOf", () => {
  it("is the thread's root, whatever the form; the fallback for an id that is none", () => {
    expect(rootTsOf("T1:C1:17.5")).toBe("17.5");
    expect(rootTsOf("C1:17.5")).toBe("17.5");
    expect(rootTsOf("odd", "9.9")).toBe("9.9");
  });
});
