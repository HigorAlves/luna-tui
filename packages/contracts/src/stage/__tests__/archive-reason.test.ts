import { describe, expect, it } from "vitest";

import { ArchiveInput, ArchiveReason } from "../../index.ts";

describe("why a ticket was archived", () => {
  it("keeps every reason it had, and adds a person's cancel of a draft and a closed security alert", () => {
    expect(ArchiveReason.options).toEqual(["duplicate", "sla_expired", "rejected", "not_for_agent", "pr_closed", "no_setup", "no_answer", "split", "cancelled", "alert_closed"]);
  });

  it("takes `alert_closed` from the machine alone: only GitHub says an alert closed", () => {
    expect(ArchiveInput.safeParse({ reason: "alert_closed" }).success).toBe(false);
  });

  it("takes `cancelled` only from the board's move out of Intake, never as an archive's reason from a client", () => {
    expect(ArchiveInput.safeParse({ reason: "cancelled" }).success).toBe(false);
    expect(ArchiveInput.safeParse({ reason: "split" }).success).toBe(false);
    for (const reason of ["duplicate", "sla_expired", "rejected", "not_for_agent", "pr_closed", "no_setup", "no_answer"]) expect(ArchiveInput.safeParse({ reason }).success, reason).toBe(true);
  });
});

describe("an inbox ticket's action", () => {
  it("declares the note a send-back asks for, and keeps an action of another kind as it is", async () => {
    const { InboxAction } = await import("../../index.ts");
    const sendBack = { id: "request_changes", allowed: true, reason: null, confirm: null, needsReason: true };
    expect(InboxAction.parse(sendBack)).toEqual(sendBack);
    const plain = { id: "open", allowed: true, reason: null, confirm: null };
    expect(InboxAction.parse(plain)).toEqual(plain);
    expect(InboxAction.safeParse({ ...sendBack, needsReason: "yes" }).success).toBe(false);
  });
});
