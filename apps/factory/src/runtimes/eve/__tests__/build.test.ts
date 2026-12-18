import { resolveEngine } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { evePacks } from "../build.ts";
import { appName } from "../compile.ts";

describe("evePacks", () => {
  it("builds an eve agent only for a pack whose engines allow eve, and for each helper on an eve engine that a stage on another runtime reaches", () => {
    // triage's reply-drafter is a native subagent of its own app on eve; verifying's second opinion is Codex's under Claude's stage.
    const packs = evePacks();
    const names = packs.map(appName);
    expect(new Set(names).size).toBe(names.length);
    expect(names).toContain("triage");
    expect(names).toContain("verifying--second-opinion");
    expect(names).not.toContain("implementing");
    for (const pack of packs) expect(pack.engines.allowed.some((id) => resolveEngine(id).runtime === "eve"), appName(pack)).toBe(true);
    expect(evePacks(["triage", "implementing"]).map((p) => p.id)).toEqual(["triage"]);
    expect(evePacks(["verifying--second-opinion"])).toEqual([expect.objectContaining({ id: "verifying", agent: "second-opinion", writable: false })]);
  });
});
