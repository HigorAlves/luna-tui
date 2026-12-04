import { describe, expect, it } from "vitest";

import { approvedOnHead, approversOnHead, objectionOnPr } from "../review-rule.ts";
import { isSelf, readSelf, selfOf } from "../self.ts";

const HEAD = "a".repeat(40);
const review = (author: string, state: string) => ({ author, state, commitId: HEAD, association: "COLLABORATOR" });

describe("the machine's own logins", () => {
  it("is a set, compared without case; nobody is in it by having no login", () => {
    const me = selfOf(["Work", "home"]);
    expect([isSelf(me, "work"), isSelf(me, "HOME"), isSelf(me, "ana"), isSelf(me, null), isSelf(me, undefined)]).toEqual([true, true, false, false, false]);
  });

  it("is unknown (null) when it cannot be read, or is empty", async () => {
    expect(await readSelf({ selfLogins: async () => ["me"] })).toEqual(selfOf(["me"]));
    expect(await readSelf({ selfLogins: async () => Promise.reject(new Error("401")) })).toBeNull();
    expect(await readSelf({ selfLogins: async () => [] })).toBeNull();
  });

  it("never counts an approval by any of its own accounts, nor an objection", () => {
    const me = selfOf(["work", "home"]);
    expect(approversOnHead([review("ana", "APPROVED"), review("Home", "APPROVED"), review("work", "APPROVED")], HEAD, me)).toEqual(["ana"]);
    expect(objectionOnPr([review("home", "CHANGES_REQUESTED")], me)).toBeNull();
    expect(objectionOnPr([review("ana", "CHANGES_REQUESTED")], me)).toBe("ana");
  });

  it("counts no approval from a set that could not be read, or is empty", () => {
    expect(approvedOnHead([review("ana", "APPROVED")], HEAD, null)).toBe(false);
    expect(approvedOnHead([review("ana", "APPROVED")], HEAD, selfOf([]))).toBe(false);
  });
});
