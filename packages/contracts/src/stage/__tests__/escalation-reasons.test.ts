import { describe, expect, it } from "vitest";

import { AGENT_ESCALATION_REASONS, EscalationReason, MACHINE_ESCALATION_REASONS, escalationReasonsText } from "../stage.ts";

describe("escalationReasonsText", () => {
  const lines = escalationReasonsText().split("\n");
  const last = lines.at(-1) ?? "";

  it("lists each reason an agent may give, with its meaning, one line each", () => {
    for (const [reason, meaning] of Object.entries(AGENT_ESCALATION_REASONS)) expect(lines, reason).toContain(`- \`${reason}\`: ${meaning}`);
  });

  it("names each reason that only the machine sets in the closing line, and none of the agent's", () => {
    expect(last.startsWith("Do not use ")).toBe(true);
    expect(last.endsWith(" The machine sets them.")).toBe(true);
    for (const reason of MACHINE_ESCALATION_REASONS) expect(last, reason).toContain(`\`${reason}\``);
    for (const reason of Object.keys(AGENT_ESCALATION_REASONS)) expect(last, reason).not.toContain(`\`${reason}\``);
  });

  it("joins the machine's reasons with commas and `or` before the last", () => {
    const names = MACHINE_ESCALATION_REASONS.map((r) => `\`${r}\``);
    expect(last).toBe(`Do not use ${names.slice(0, -1).join(", ")} or ${names.at(-1)}. The machine sets them.`);
  });

  it("covers every escalation reason exactly once, as an agent's or as the machine's", () => {
    const all = [...Object.keys(AGENT_ESCALATION_REASONS), ...MACHINE_ESCALATION_REASONS].sort();
    expect(all).toEqual([...EscalationReason.options].sort());
  });
});
