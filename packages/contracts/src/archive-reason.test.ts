import { describe, expect, it } from "vitest";

import { ArchiveInput, ArchiveReason } from "./index.ts";

describe("why a ticket was archived", () => {
  it("keeps every reason it had, and adds a person's cancel of a draft", () => {
    expect(ArchiveReason.options).toEqual(["duplicate", "sla_expired", "rejected", "not_for_agent", "pr_closed", "no_setup", "no_answer", "split", "cancelled"]);
  });

  it("takes `cancelled` only from the board's move out of Intake, never as an archive's reason from a client", () => {
    expect(ArchiveInput.safeParse({ reason: "cancelled" }).success).toBe(false);
    expect(ArchiveInput.safeParse({ reason: "split" }).success).toBe(false);
    for (const reason of ["duplicate", "sla_expired", "rejected", "not_for_agent", "pr_closed", "no_setup", "no_answer"]) expect(ArchiveInput.safeParse({ reason }).success, reason).toBe(true);
  });
});
