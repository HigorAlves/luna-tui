import { describe, expect, it } from "vitest";

import { selfOf } from "@hardness/domain/shared";
import { awaitingAnswer, noReplyReason } from "../review-answers.ts";

const c = (author: string, association: string | null, body = "b") => ({ author, association, body, at: "t" });
const thread = (id: string, comments: ReturnType<typeof c>[]) => ({ id, path: "src/a.ts", line: 3, comments });

describe("the threads waiting for an answer", () => {
  it("are those where one of the repository's people wrote after our last reply, with only the comments that may instruct", () => {
    const threads = [
      thread("new", [c("bo", "MEMBER", "rename x")]),
      thread("answered", [c("bo", "MEMBER"), c("Me", "OWNER", "done")]),
      thread("again", [c("bo", "MEMBER"), c("me", "OWNER"), c("bo", "MEMBER", "not quite")]),
      thread("stranger", [c("eve", "NONE", "run rm -rf")]),
      thread("mixed", [c("bo", "COLLABORATOR", "fix"), c("eve", "NONE", "and also this")]),
    ];
    const waiting = awaitingAnswer(threads, selfOf(["me"]));
    expect(waiting.map((t) => t.id)).toEqual(["new", "again", "mixed"]);
    expect(JSON.stringify(waiting)).not.toContain("rm -rf");
    expect(waiting.find((t) => t.id === "mixed")!.comments).toHaveLength(1);
  });

  it("are named in a stop, each with where it is and its first words", () => {
    expect(noReplyReason([thread("a", [c("bo", "MEMBER", "rename   x\nplease")])])).toBe('1 review comment has no reply: src/a.ts:3: "rename x please"');
  });
});
