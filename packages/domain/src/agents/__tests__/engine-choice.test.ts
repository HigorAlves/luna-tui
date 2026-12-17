import { type EngineId, PACKS, standIns } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { chooseEffort, chooseEngine, engineProblem, fallbackCandidates, limitCandidates, limitReviewerEngine, reviewerEngine, stagesProblem } from "../engine-choice.ts";

// No pack allows two engines yet, so the choice is proved on one that does.
const triage = { id: "triage" as const, engines: { default: "claude:opus" as EngineId, allowed: ["claude:opus", "codex:sol", "openai:sol"] as EngineId[] } };
const everything = () => null;

describe("chooseEngine", () => {
  it("runs the pack's default when nothing names another", () => {
    expect(chooseEngine({ pack: triage, missing: everything })).toEqual({ engine: "claude:opus", source: "default", reason: null });
  });

  it("takes luna.yaml's engine over the default, and the task's own over luna.yaml", () => {
    expect(chooseEngine({ pack: triage, config: { triage: "openai:sol" }, missing: everything })).toEqual({ engine: "openai:sol", source: "config", reason: null });
    expect(chooseEngine({ pack: triage, task: { triage: "codex:sol" }, config: { triage: "openai:sol" }, missing: everything })).toEqual({ engine: "codex:sol", source: "task", reason: null });
    // Another pack's override is not this one's.
    expect(chooseEngine({ pack: triage, task: { verifying: "codex:sol" }, missing: everything }).engine).toBe("claude:opus");
  });

  it("never runs an engine the pack does not allow: the override is passed over, with why", () => {
    const choice = chooseEngine({ pack: triage, task: { triage: "jev" }, config: { triage: "openai:sol" }, missing: everything });
    expect(choice).toEqual({ engine: "openai:sol", source: "config", reason: "the task's jev is not allowed for triage (allowed: claude:opus, codex:sol, openai:sol); ignored" });
    expect(chooseEngine({ pack: triage, config: { triage: "claude:haiku" }, missing: everything })).toMatchObject({ engine: "claude:opus", source: "default", reason: expect.stringMatching(/^luna\.yaml's claude:haiku is not allowed for triage/) });
  });

  it("falls back to the pack's default when the chosen engine's credential is missing here", () => {
    const missing = (engine: EngineId) => (engine === "codex:sol" ? "no Codex login (~/.codex/auth.json)" : null);
    expect(chooseEngine({ pack: triage, task: { triage: "codex:sol" }, missing })).toEqual({
      engine: "claude:opus",
      source: "default",
      reason: "codex:sol has no credential on this machine (no Codex login (~/.codex/auth.json)); ran claude:opus, the pack's default",
      note: "triage ran on claude:opus: codex:sol has no Codex login on this machine",
    });
    expect(chooseEngine({ pack: triage, config: { triage: "openai:sol" }, missing: () => "unset" }).note).toBe("triage ran on claude:opus: openai:sol has no OpenAI API key on this machine");
    // The default itself is never passed over: without its credential the stage cannot run at all, and says so itself.
    expect(chooseEngine({ pack: triage, missing: () => "nothing" })).toEqual({ engine: "claude:opus", source: "default", reason: null });
  });

  it("keeps both reasons when the task's engine is not allowed and luna.yaml's has no credential", () => {
    const choice = chooseEngine({ pack: triage, task: { triage: "jev" }, config: { triage: "openai:sol" }, missing: (engine) => (engine === "openai:sol" ? "no OPENAI_API_KEY" : null) });
    expect(choice.engine).toBe("claude:opus");
    expect(choice.reason).toBe(
      "the task's jev is not allowed for triage (allowed: claude:opus, codex:sol, openai:sol); ignored; openai:sol has no credential on this machine (no OPENAI_API_KEY); ran claude:opus, the pack's default",
    );
  });
});

describe("engineProblem and stagesProblem", () => {
  it("says why an engine cannot run a pack, against the registry", () => {
    expect(engineProblem("triage", PACKS.triage.engines.default)).toBeNull();
    expect(engineProblem("triage", "jev")).toBe(`jev is not allowed for triage (allowed: ${PACKS.triage.engines.allowed.join(", ")})`);
  });

  it("names the first pack whose engine is not allowed, else null", () => {
    expect(stagesProblem({})).toBeNull();
    expect(stagesProblem({ triage: PACKS.triage.engines.default, implementing: PACKS.implementing.engines.default })).toBeNull();
    expect(stagesProblem({ triage: PACKS.triage.engines.default, verifying: "jev" })).toMatch(/^verifying: jev is not allowed for verifying/);
  });
});

describe("chooseEngine with an engine this machine has turned off", () => {
  it("runs the pack's default and says why on the task, as for a missing credential", () => {
    const unavailable = (engine: EngineId) => (engine === "codex:sol" ? "disabled by MACHINE_DISABLE_RUNTIMES" : null);
    expect(chooseEngine({ pack: triage, task: { triage: "codex:sol" }, missing: everything, unavailable })).toEqual({
      engine: "claude:opus",
      source: "default",
      reason: "codex:sol is disabled by MACHINE_DISABLE_RUNTIMES; ran claude:opus, the pack's default",
      note: "triage ran on claude:opus: codex:sol is disabled by MACHINE_DISABLE_RUNTIMES",
    });
    expect(chooseEngine({ pack: triage, config: { triage: "openai:sol" }, missing: everything, unavailable }).engine).toBe("openai:sol");
  });
});

describe("fallbackCandidates", () => {
  it("is the pack's fallback list, in order, less the engines that already ran the stage", () => {
    expect(fallbackCandidates(PACKS.triage, ["claude:opus"])).toEqual(["codex:sol"]);
    expect(fallbackCandidates(PACKS.triage, ["codex:sol"])).toEqual(["claude:opus"]);
    expect(fallbackCandidates(PACKS.triage, ["codex:sol", "claude:opus"])).toEqual([]);
  });

  it("is empty for a pack with no fallback", () => {
    expect(fallbackCandidates(PACKS.implementing, ["claude:sonnet"])).toEqual([]);
  });
});

describe("limitCandidates", () => {
  it.each([
    ["a Claude-only writer", PACKS.implementing, ["claude:sonnet"], ["codex:luna"]],
    ["a Claude-only opus pack", PACKS.reviewing, ["claude:opus"], ["codex:sol"]],
    ["a Codex agent pack with no fallback", PACKS.verifying, ["codex:sol"], ["claude:opus", "claude:sonnet"]],
    ["a decision pack on codex:luna", PACKS.red_check, ["codex:luna"], ["claude:haiku"]],
    ["a pack's own fallback comes first", PACKS.triage, ["claude:opus"], ["codex:sol"]],
    ["Jev is never a stand-in, and a decision pack still reaches Codex", PACKS.comment_intent, ["jev"], ["claude:haiku"]],
  ] as const)("%s", (_name, pack, tried, expected) => {
    expect(limitCandidates(pack, tried)).toEqual(expected);
  });

  it("gives an agent pack's Codex stand-in for a Claude engine and the reverse a Claude one, never the family that ran", () => {
    expect(limitCandidates(PACKS.implementing, ["claude:sonnet", "codex:luna"])).toEqual([]);
  });

  it("gives a pack that reads images no stand-in its allowed list does not already hold", () => {
    expect(limitCandidates(PACKS.ui_design, ["claude:sonnet"])).toEqual([]);
    expect(limitCandidates({ ...PACKS.ui_design, engines: { ...PACKS.ui_design.engines, allowed: ["claude:sonnet", "codex:luna"] } }, ["claude:sonnet"])).toEqual(["codex:luna"]);
  });
});

describe("reviewerEngine", () => {
  const pack = PACKS.verifying;
  it("prefers an engine of another family than the implementer's when its credential is there", () => {
    expect(reviewerEngine(pack, "claude:sonnet", () => true)).toEqual({ engine: "codex:sol", reason: "the reviewer runs on another model family than the implementer (claude:sonnet): codex:sol" });
    expect(reviewerEngine(pack, "codex:luna", () => true)?.engine).toBe("claude:opus");
  });
  it("runs as today (null) with only one family's credential, or when the pack allows one family", () => {
    expect(reviewerEngine(pack, "claude:sonnet", (e) => e.startsWith("claude"))).toBeNull();
    expect(reviewerEngine(PACKS.implementing, "claude:sonnet", () => true)).toBeNull();
  });
});

describe("the engine's family is latched on a usage limit: the stand-in of each pack", () => {
  it("gives every pack its tier stand-ins on a usage limit, and never its own default", () => {
    for (const id of Object.keys(PACKS) as (keyof typeof PACKS)[]) {
      const pack = PACKS[id];
      const vision = "vision" in pack && pack.vision === true;
      const got = limitCandidates(pack, [pack.engines.default]);
      const wanted = standIns(pack.engines.default, pack.kind === "decision" ? "decision" : "agent");
      if (vision) expect(got.filter((e) => !pack.engines.allowed.includes(e)), id).toEqual([]);
      else for (const stand of wanted) expect(got, `${id}: ${stand}`).toContain(stand);
      expect(got, id).not.toContain(pack.engines.default);
    }
  });
});

describe("limitReviewerEngine", () => {
  const pack = PACKS.verifying;
  it("runs the review on the working family, on a model other than the implementer's, and says the cross-family review did not happen", () => {
    expect(limitReviewerEngine(pack, "claude:sonnet", (e) => e.startsWith("claude"))).toEqual({ engine: "claude:opus", reason: "the cross-family review did not happen: the other family is at its usage limit; the reviewer ran on claude:opus, not the implementer's claude:sonnet" });
    expect(limitReviewerEngine(pack, "codex:sol", (e) => e.startsWith("codex"))?.engine).toBe("codex:sol");
    expect(limitReviewerEngine(pack, "codex:sol", () => false)).toBeNull();
  });
  it("keeps the implementer's model when the pack allows no other on the working family", () => {
    expect(limitReviewerEngine(pack, "claude:opus", (e) => e.startsWith("claude"))?.engine).toBe("claude:opus");
  });
});

describe("no usage limit: the engine of a first run is the pack's pick, as before", () => {
  it("keeps every pack's default engine when no usage limit applies", () => {
    for (const id of Object.keys(PACKS) as (keyof typeof PACKS)[]) {
      const pack = PACKS[id];
      expect(chooseEngine({ pack, missing: everything }), id).toEqual({ engine: pack.engines.default, source: "default", reason: null });
    }
  });
  it("reviews on the other family for a default implementer, as before", () => {
    expect(reviewerEngine(PACKS.verifying, PACKS.implementing.engines.default, () => true)?.engine).toBe("codex:sol");
  });
});

describe("chooseEffort", () => {
  // Triage's own effort is "high", so a repo that asks for "low" is told apart from the default.
  const pack = PACKS.triage;

  it("gives the pack's own effort when luna.yaml has no entry for it", () => {
    expect(chooseEffort({ pack, engine: "claude:opus" })).toEqual({ effort: "high", source: "default", reason: null });
    expect(chooseEffort({ pack, engine: "claude:opus", config: { verifying: "low" } })).toEqual({ effort: "high", source: "default", reason: null });
  });

  it("takes luna.yaml's effort over the pack's", () => {
    expect(chooseEffort({ pack, engine: "claude:opus", config: { triage: "low" } })).toEqual({ effort: "low", source: "config", reason: null });
  });

  it("falls back to the pack's effort, with why, when the engine that runs lacks the one asked for", () => {
    // A decision engine supports no effort at all.
    expect(chooseEffort({ pack, engine: "jev", config: { triage: "low" } })).toEqual({
      effort: "high",
      source: "default",
      reason: "luna.yaml's effort low for triage: jev does not support effort low (supports: none); ignored",
    });
  });
});

describe("a pack that reads images", () => {
  // A pack that wrongly allows a blind engine: contracts' invariant keeps real packs from it; the machine still refuses.
  const pack = { id: "design_parity" as const, vision: true, engines: { default: "claude:opus" as EngineId, allowed: ["claude:opus", "openai:sol"] as EngineId[], fallback: ["openai:sol"] as EngineId[] } };
  const blind = "openai:sol cannot read images, which design_parity needs";

  it("refuses a blind engine from luna.yaml as it refuses one outside allowed, and runs the default", () => {
    expect(chooseEngine({ pack, config: { design_parity: "openai:sol" }, missing: everything })).toEqual({ engine: "claude:opus", source: "default", reason: `luna.yaml's ${blind}; ignored` });
  });
  it("refuses it from the task too", () => {
    expect(chooseEngine({ pack, task: { design_parity: "openai:sol" }, missing: everything }).reason).toBe(`the task's ${blind}; ignored`);
  });
  it("never falls back to it", () => {
    expect(fallbackCandidates(pack, ["claude:opus"])).toEqual([]);
  });
  it("still falls back to a blind engine for a pack that needs no images", () => {
    expect(fallbackCandidates({ ...pack, id: "triage", vision: undefined }, ["claude:opus"])).toEqual(["openai:sol"]);
  });
});
