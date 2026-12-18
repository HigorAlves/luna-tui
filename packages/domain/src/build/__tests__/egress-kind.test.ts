import { PACKS, type Pack } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { egressKindOf } from "../egress-kind.ts";

describe("egressKindOf", () => {
  it("gives the engines' hosts only to a pack whose network is engine", () => {
    expect(egressKindOf(PACKS.code_map)).toBe("pack");
  });

  it("adds GitHub's hosts for a pack whose network is github", () => {
    expect(egressKindOf(PACKS.plan)).toBe("github");
  });

  it("gives the agent list to a pack with full network", () => {
    expect(egressKindOf(PACKS.implementing)).toBe("agent");
  });

  it("gives the agent list to a decision pack, whatever its fields", () => {
    expect(PACKS.risk_score.kind).toBe("decision");
    expect(egressKindOf(PACKS.risk_score)).toBe("agent");
    // A decision pack has no network of its own: the list stays the agent's even if one were set.
    expect(egressKindOf({ ...PACKS.risk_score, network: "engine" } as unknown as Pack)).toBe("agent");
  });
});
