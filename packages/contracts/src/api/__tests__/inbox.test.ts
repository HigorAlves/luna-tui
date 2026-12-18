import { describe, expect, it } from "vitest";

import { InboxPatch } from "../inbox.ts";

describe("InboxPatch", () => {
  it("refuses an empty patch, and says which fields it wants", () => {
    const got = InboxPatch.safeParse({});
    expect(got.success).toBe(false);
    expect(got.error?.issues[0]?.message).toBe("name snoozedUntil, done or seen");
  });

  it("accepts a patch of any one field", () => {
    for (const patch of [{ done: true }, { seen: false }, { snoozedUntil: "2027-01-31T10:00:00Z" }]) expect(InboxPatch.safeParse(patch).success, JSON.stringify(patch)).toBe(true);
  });

  it("accepts a null `snoozedUntil`, which ends a snooze, as a change", () => {
    expect(InboxPatch.safeParse({ snoozedUntil: null }).success).toBe(true);
  });

  it("accepts `done: false` as a change, not as an empty one", () => {
    expect(InboxPatch.safeParse({ done: false }).success).toBe(true);
  });

  it("refuses a field it does not know", () => {
    expect(InboxPatch.safeParse({ done: true, pinned: true }).success).toBe(false);
  });
});
