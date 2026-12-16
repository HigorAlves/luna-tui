import { describe, expect, it, vi } from "vitest";
import { fakeGitHub } from "@hardness/testing/github";

import { followUp } from "../thread-followup.ts";

describe("followUp", () => {
  it("posts a reply without the review category a model put in front of it", async () => {
    const replyToThread = vi.fn(async () => ({ id: "c1", url: "u" }));
    const github = fakeGitHub({ threadResolved: async () => false, replyToThread, resolveThread: async () => {} });
    await followUp(github, "o/a", [{ threadId: "t1", body: "ACTION. Already fixed in 2aa282c.", resolve: true }]);
    expect(replyToThread).toHaveBeenCalledWith("o/a", "t1", "Already fixed in 2aa282c.");
  });
});
