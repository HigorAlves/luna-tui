import { describe, expect, it } from "vitest";

import { CONSUMED_FROM, DesignConfig, FACTORY_DEFAULTS, configKeys, designSettings, factoryConfigOf } from "../config-v22.ts";
import { SCORING_DEFAULTS } from "../../stage/scoring.ts";
import { LunaConfig } from "../../stage/stage.ts";

describe("the diagram's config defaults", () => {
  it("are the numbers the diagram draws", () => {
    expect(FACTORY_DEFAULTS.dedup).toEqual({ duplicate: 0.9, related: 0.7, ask_below: 0.7, lookback_days: 90 });
    expect(FACTORY_DEFAULTS.triage.confidence).toEqual({ kind: 0.8, size: 0.6, urgency: 0.7, risk: 0.85, archive: 0.9 });
    expect(FACTORY_DEFAULTS.plan).toMatchObject({ coverage_score_min: 0.85, coverage_rounds: 3, plan_check_retries: 2, approvers: { low: 1, medium: 1, high: 1, outside_owning_team: true } });
    expect(FACTORY_DEFAULTS.size).toEqual({ target_loc: [1000, 2000], hard_limit_loc: 2500, max_children: 8, max_rounds: 3, depth: 2 });
    expect(FACTORY_DEFAULTS.build).toEqual({ max_iterations: 15, max_tokens: 2_000_000, max_minutes: 90, backoff_minutes: [1, 30], regression_full_suite_minutes: 10, no_progress_minutes: 45, writers: 2, parallel_min_steps: 8 });
    expect(FACTORY_DEFAULTS.verify).toMatchObject({ coverage_drop_max: 0.5, mutation: { command: null, min_score: 0.6 }, build_rounds: 1, env_flake_retries: 1, ci_flaky_reruns: 2, auto_rebase: 1 });
    expect(FACTORY_DEFAULTS.evidence).toMatchObject({ video_budget_s: 240, regenerate: 1, storage: "release_asset", retention_days: 180 });
    expect(FACTORY_DEFAULTS.ship).toMatchObject({ preview: "off", auto_merge: "medium_when_review_required", merge: { method: "squash", queue: true, delete_branch: true, commit_template: null }, stale_days: 14, poll_minutes: 5 });
  });

  it("scope the ticket machine to nobody until a repo says whose tickets are its own, and settle a burst of edits for a minute", () => {
    expect(FACTORY_DEFAULTS.tickets).toEqual({ assignees: [], teams: [], debounce_seconds: 60, auto: "off", sla: { acknowledge_hours: 24, resolve_days: { P0: 2, P1: 7, P2: 30, P3: 90 }, stale_days: 30, needs_info_reminder_days: 3, needs_info_park_days: 10 } });
    expect(factoryConfigOf({ tickets: { assignees: ["ana"] } }).tickets).toMatchObject({ assignees: ["ana"], teams: [], debounce_seconds: 60, auto: "off" });
    expect(LunaConfig.safeParse({ tickets: { teams: ["payments"], debounce_seconds: 30 } }).success).toBe(true);
    expect(LunaConfig.safeParse({ tickets: { debounce_seconds: -1 } }).success).toBe(false);
    expect(LunaConfig.safeParse({ tickets: { assignees: Array(500).fill("x") } }).success).toBe(false);
    expect(LunaConfig.safeParse({ tickets: { nope: 1 } }).success).toBe(false);
  });

  it("keep the old intake behaviour behind tickets.auto: on, and refuse anything else", () => {
    expect(LunaConfig.safeParse({ tickets: { auto: "on" } }).success).toBe(true);
    expect(LunaConfig.safeParse({ tickets: { auto: "maybe" } }).success).toBe(false);
    expect(LunaConfig.safeParse({ tickets: { sla: { stale_days: 10, resolve_days: { P0: 1 } } } }).success).toBe(true);
    expect(LunaConfig.safeParse({ tickets: { sla: { stale_days: -1 } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ tickets: { sla: { nope: 1 } } }).success).toBe(false);
    expect(factoryConfigOf({ tickets: { sla: { resolve_days: { P0: 1 } } } }).tickets.sla.resolve_days).toEqual({ P0: 1, P1: 7, P2: 30, P3: 90 });
  });

  it("carry the scoring module's weights and bands", () => {
    expect(FACTORY_DEFAULTS.scoring.weights).toEqual(SCORING_DEFAULTS.weights);
    expect(FACTORY_DEFAULTS.scoring.bands).toEqual(SCORING_DEFAULTS.bands);
  });

  it("name, for every key, the wave that reads it", () => {
    // `sandbox.guard` has no default on purpose: the machine's policy decides. The test names its keys here.
    const keys = [...configKeys(), "sandbox.guard.trusted", "sandbox.guard.untrusted", "sandbox.guard.block_severity"];
    expect(keys.length).toBeGreaterThan(60);
    expect(keys.filter((k) => CONSUMED_FROM[k] === undefined)).toEqual([]);
    expect(Object.keys(CONSUMED_FROM).filter((k) => !keys.includes(k))).toEqual([]);
    expect(new Set(Object.values(CONSUMED_FROM))).toEqual(new Set([8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21]));
  });

  it("waits for CI before a review by default, and names no licence", () => {
    expect(FACTORY_DEFAULTS.review).toMatchObject({ wait_for_ci: "on", licenses: { allow: [], deny: [] } });
    for (const key of ["wait_for_ci", "licenses.allow", "licenses.deny"]) expect(CONSUMED_FROM[`review.${key}`], key).toBe(20);
    expect(factoryConfigOf({ review: { wait_for_ci: "off", licenses: { deny: ["AGPL-3.0"] } } }).review).toMatchObject({ wait_for_ci: "off", licenses: { allow: [], deny: ["AGPL-3.0"] } });
    const accepts = (review: unknown) => LunaConfig.safeParse({ review }).success;
    expect(accepts({ wait_for_ci: "off", licenses: { allow: ["MIT", "Apache-2.0"], deny: ["AGPL-3.0-only"] } })).toBe(true);
    for (const bad of [{ wait_for_ci: "maybe" }, { licenses: { allow: "MIT" } }, { licenses: { allow: [""] } }, { licenses: { allow: ["a\nb"] } }, { licenses: { other: [] } }, { licenses: { deny: Array.from({ length: 201 }, (_, i) => `L-${i}`) } }]) expect(accepts(bad), JSON.stringify(bad)).toBe(false);
  });

  it("takes `verify.cache_env` as environment variable names only, at most eight, and none by default", () => {
    expect(FACTORY_DEFAULTS.verify.cache_env).toEqual([]);
    expect(factoryConfigOf({ verify: { cache_env: ["TURBO_CACHE_DIR"] } }).verify.cache_env).toEqual(["TURBO_CACHE_DIR"]);
    const accepts = (names: unknown) => LunaConfig.safeParse({ verify: { cache_env: names } }).success;
    expect(accepts(["TURBO_CACHE_DIR", "YARN_CACHE_FOLDER"])).toBe(true);
    for (const bad of [["/tmp/cache"], ["npm_config_cache"], ["A B"], ["1ABC"], ["A=b"], ["PATH"], ["HOME"], ["LD_PRELOAD"], ["HARDNESS_X"], Array.from({ length: 9 }, (_, i) => `CACHE_${i}`)]) expect(accepts(bad), JSON.stringify(bad)).toBe(false);
  });

  it("takes `verify.beside_tests` as `off` or a cpu and memory share in (0, 1], one half each by default", () => {
    expect(FACTORY_DEFAULTS.verify.beside_tests).toEqual({ cpu: 0.5, memory: 0.5 });
    expect(factoryConfigOf({ verify: { beside_tests: "off" } }).verify.beside_tests).toBe("off");
    expect(factoryConfigOf({ verify: { beside_tests: { cpu: 0.75 } } }).verify.beside_tests).toEqual({ cpu: 0.75, memory: 0.5 });
    const accepts = (value: unknown) => LunaConfig.safeParse({ verify: { beside_tests: value } }).success;
    for (const good of ["off", { cpu: 1, memory: 0.1 }, { cpu: 0.5 }]) expect(accepts(good), JSON.stringify(good)).toBe(true);
    for (const bad of ["on", 0, { cpu: 0, memory: 0.5 }, { cpu: 0.5, memory: 1.1 }, { cpu: -1 }, { cpus: 0.5 }]) expect(accepts(bad), JSON.stringify(bad)).toBe(false);
  });

  it("mark exactly the keys whose default already equals today's constant as wave 8", () => {
    expect(Object.entries(CONSUMED_FROM).filter(([, w]) => w === 8).map(([k]) => k).sort()).toEqual(
      ["plan.coverage_rounds", "plan.plan_check_retries", "ship.stale_days", "verify.auto_rebase", "verify.ci_flaky_reruns", "verify.env_flake_retries"].sort(),
    );
  });
});

describe("the triage council section", () => {
  it("defaults to on with a bar of 0.8, read from wave 19", () => {
    expect(FACTORY_DEFAULTS.triage.council).toEqual({ enabled: true, bar: 0.8 });
    for (const key of ["enabled", "bar"]) expect(CONSUMED_FROM[`triage.council.${key}`], key).toBe(19);
    expect(factoryConfigOf({ triage: { council: { bar: 0.9 } } }).triage.council).toEqual({ enabled: true, bar: 0.9 });
  });

  it("is accepted in a luna.yaml; a bar over 1 and an unknown key are refused", () => {
    expect(LunaConfig.safeParse({ triage: { council: { enabled: false, bar: 0.5 } } }).success).toBe(true);
    expect(LunaConfig.safeParse({ triage: { council: { bar: 1.5 } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ triage: { council: { members: 3 } } }).success).toBe(false);
  });
});

describe("the plan council section", () => {
  it("defaults to on, two rounds, high risk or an L or XL card, read from wave 19", () => {
    expect(FACTORY_DEFAULTS.plan.council).toEqual({ enabled: true, rounds: 2, on_risk: "high", on_size: ["L", "XL"], counts_as_pass: true });
    for (const key of ["enabled", "rounds", "on_risk", "on_size", "counts_as_pass"]) expect(CONSUMED_FROM[`plan.council.${key}`], key).toBe(19);
    expect(factoryConfigOf({ plan: { council: { rounds: 1 } } }).plan.council).toEqual({ enabled: true, rounds: 1, on_risk: "high", on_size: ["L", "XL"], counts_as_pass: true });
    expect(factoryConfigOf({ plan: { council: { counts_as_pass: false } } }).plan.council.counts_as_pass).toBe(false);
  });

  it("is accepted in a luna.yaml; a third round, an unknown size and an unknown key are refused", () => {
    expect(LunaConfig.safeParse({ plan: { council: { enabled: false, rounds: 1, on_size: ["XL"] } } }).success).toBe(true);
    expect(LunaConfig.safeParse({ plan: { council: { rounds: 3 } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ plan: { council: { on_size: ["huge"] } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ plan: { council: { members: 3 } } }).success).toBe(false);
  });
});

describe("the economy section", () => {
  it("defaults to the guard on, facts on and pruning proposed, read from wave 19", () => {
    expect(FACTORY_DEFAULTS.economy).toEqual({ loop_guard: "on", facts: "on", tool_prune: "propose", propose_every: 3, promote_cards: 5, guard: { judge_confidence: 0.7, redirects: 1, backstop_mult: 2.5, envelope_min_samples: 5, repeat_stop: 5 }, prune: { runs: 10, min_cards: 2, cards: 5 } });
    for (const key of configKeys().filter((k) => k.startsWith("economy."))) expect(CONSUMED_FROM[key], key).toBe(19);
  });

  it("takes a repository's value over the default and refuses an unknown key or value", () => {
    expect(factoryConfigOf({ economy: { facts: "free", guard: { redirects: 2 } } }).economy).toMatchObject({ facts: "free", loop_guard: "on", guard: { redirects: 2, judge_confidence: 0.7 } });
    expect(LunaConfig.safeParse({ economy: { facts: "free" } }).success).toBe(true);
    expect(LunaConfig.safeParse({ economy: { fact: "free" } }).success).toBe(false);
    expect(LunaConfig.safeParse({ economy: { facts: "maybe" } }).success).toBe(false);
    expect(LunaConfig.safeParse({ economy: { guard: { judge_confidence: 2 } } }).success).toBe(false);
  });
});

describe("the loop caps", () => {
  it("default to today's three, are read from wave 12, and a repository's value wins", () => {
    expect(FACTORY_DEFAULTS.verify).toMatchObject({ e2e_rounds: 3, ci_rounds: 3 });
    for (const key of ["verify.e2e_rounds", "verify.ci_rounds"]) expect(CONSUMED_FROM[key], key).toBe(12);
    expect(CONSUMED_FROM["evidence.retention_days"]).toBe(12);
    expect(factoryConfigOf({ verify: { e2e_rounds: 5 } }).verify).toMatchObject({ e2e_rounds: 5, ci_rounds: 3 });
  });
});

describe("the sandbox's size and keep", () => {
  it("defaults to two CPUs, four gigabytes and a day, all read from wave 11, a repository's section winning", () => {
    expect(FACTORY_DEFAULTS.sandbox).toMatchObject({ cpu: 2, memory_gb: 4, keep_hours: 24 });
    for (const key of ["sandbox.cpu", "sandbox.memory_gb", "sandbox.keep_hours"]) expect(CONSUMED_FROM[key], key).toBe(11);
    expect(factoryConfigOf({ sandbox: { cpu: 6, keep_hours: 1 } }).sandbox).toMatchObject({ cpu: 6, memory_gb: 4, keep_hours: 1 });
  });
});

describe("the wait for a repository's first graph", () => {
  it("is ten minutes by default, read from wave 11 (11b), and a repository's value wins; zero is refused", () => {
    expect(FACTORY_DEFAULTS.graph).toEqual({ stale_commits: 50, first_build_minutes: 10 });
    expect(CONSUMED_FROM["graph.first_build_minutes"]).toBe(11);
    expect(factoryConfigOf({ graph: { first_build_minutes: 3 } }).graph).toEqual({ stale_commits: 50, first_build_minutes: 3 });
    expect(LunaConfig.safeParse({ graph: { first_build_minutes: 0 } }).success).toBe(false);
  });
});

describe("the base image a repository names", () => {
  it("is none by default, read from wave 11 (11b), and a repository's value wins", () => {
    expect(FACTORY_DEFAULTS.sandbox.image).toEqual({ base: null });
    expect(CONSUMED_FROM["sandbox.image.base"]).toBe(11);
    expect(factoryConfigOf({ sandbox: { image: { base: "python:3.13-slim" } } }).sandbox.image.base).toBe("python:3.13-slim");
  });

  it("is accepted in a luna.yaml as text, and an unknown key under image is refused", () => {
    expect(LunaConfig.safeParse({ sandbox: { image: { base: "debian:12" } } }).success).toBe(true);
    expect(LunaConfig.safeParse({ sandbox: { image: { dockerfile: "x" } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ sandbox: { image: { base: 7 } } }).success).toBe(false);
  });
});

describe("factoryConfigOf", () => {
  it("is the defaults for no sections, and merges a section key by key", () => {
    expect(factoryConfigOf({})).toEqual(FACTORY_DEFAULTS);
    const merged = factoryConfigOf({ plan: { coverage_rounds: 5, approvers: { high: 3 } }, ship: { merge: { method: "rebase" } } });
    expect(merged.plan).toMatchObject({ coverage_rounds: 5, plan_check_retries: 2, approvers: { low: 1, medium: 1, high: 3, outside_owning_team: true } });
    expect(merged.ship.merge).toEqual({ method: "rebase", queue: true, delete_branch: true, commit_template: null });
  });

  it("never changes the shared defaults", () => {
    const merged = factoryConfigOf({ build: { backoff_minutes: [2, 3] } });
    merged.sandbox.egress.allow.push("x");
    expect(FACTORY_DEFAULTS.sandbox.egress.allow).toEqual([]);
    expect(FACTORY_DEFAULTS.build.backoff_minutes).toEqual([1, 30]);
  });
});

describe("the sections in a luna.yaml", () => {
  const bad = (raw: unknown) => LunaConfig.safeParse(raw);

  it("take a learning section that can only lower what the machine keeps", () => {
    expect(FACTORY_DEFAULTS.learning).toEqual({ records: true, context: "full", truth: true, traces: "host" });
    for (const key of ["records", "context", "truth", "traces"]) expect(CONSUMED_FROM[`learning.${key}`], key).toBe(18);
    expect(bad({ learning: { records: false, context: "answers", truth: false, traces: "off" } }).success).toBe(true);
    expect(bad({ learning: { traces: "metadata" } }).success).toBe(true);
    // `full` hands a container the key: a repository cannot write it.
    expect(bad({ learning: { traces: "full" } }).success).toBe(false);
    expect(bad({ learning: { context: "everything" } }).success).toBe(false);
    expect(bad({ learning: { retention: 5 } }).success).toBe(false);
    expect(factoryConfigOf({ learning: { truth: false } }).learning).toEqual({ records: true, context: "full", truth: false, traces: "host" });
  });
  it("take a repo's values", () => {
    const ok = bad({ triage: { confidence: { kind: 0.5 }, max_questions: 2 }, verify: { mutation: { command: "stryker run", min_score: 0.7 }, e2e: { deploy: { command: "make deploy" } } }, ship: { merge: { commit_template: "{{title}}" } } });
    expect(ok.success).toBe(true);
  });

  it("take the graph's staleness bar and refuse a negative one", () => {
    expect(FACTORY_DEFAULTS.graph.stale_commits).toBe(50);
    expect(bad({ graph: { stale_commits: 10 } }).success).toBe(true);
    expect(bad({ graph: { stale_commits: -1 } }).success).toBe(false);
    expect(bad({ graph: { stale: 3 } }).success).toBe(false);
  });

  it("refuse a confidence outside 0..1, a negative count, a minute that is not above zero and a count with no sane bound", () => {
    expect(bad({ dedup: { duplicate: 1.5 } }).success).toBe(false);
    expect(bad({ triage: { confidence: { risk: -0.1 } } }).success).toBe(false);
    expect(bad({ plan: { coverage_rounds: -1 } }).success).toBe(false);
    expect(bad({ plan: { coverage_rounds: 1_000_000 } }).success).toBe(false);
    expect(bad({ plan: { coverage_rounds: 1.5 } }).success).toBe(false);
    expect(bad({ build: { max_minutes: 0 } }).success).toBe(false);
    expect(bad({ ship: { poll_minutes: -5 } }).success).toBe(false);
    expect(bad({ build: { backoff_minutes: [1] } }).success).toBe(false);
    expect(bad({ ship: { stale_days: "14" } }).success).toBe(false);
  });

  it("cap the loop counts, the stale days and the not-yet-wired limits", () => {
    expect(bad({ plan: { coverage_rounds: 6 } }).success).toBe(false);
    expect(bad({ plan: { plan_check_retries: 6 } }).success).toBe(false);
    expect(bad({ plan: { coverage_rounds: 5, plan_check_retries: 5 } }).success).toBe(true);
    expect(bad({ ship: { stale_days: 0 } }).success).toBe(false);
    expect(bad({ ship: { stale_days: 61 } }).success).toBe(false);
    expect(bad({ ship: { stale_days: 60 } }).success).toBe(true);
    expect(bad({ build: { max_iterations: 51 } }).success).toBe(false);
    expect(bad({ build: { max_tokens: 20_000_001 } }).success).toBe(false);
    expect(bad({ size: { hard_limit_loc: 100_001 } }).success).toBe(false);
    expect(bad({ size: { hard_limit_loc: 100_000 } }).success).toBe(true);
    expect(bad({ size: { max_children: 21 } }).success).toBe(false);
    expect(bad({ size: { depth: 4 } }).success).toBe(false);
    for (const sla of ["triage", "plan", "ship"] as const) expect(bad({ [sla]: { sla: { reminder_days: 366 } } }).success).toBe(false);
    expect(bad({ ship: { sla: { escalate_days: 365 } } }).success).toBe(true);
  });

  it("refuse an unknown key inside a new section, naming it", () => {
    const r = bad({ triage: { confidence: { kind: 0.5, mood: 1 } } });
    expect(r.success).toBe(false);
    if (!r.success) expect(JSON.stringify(r.error.issues)).toContain("mood");
    expect(bad({ ship: { merge: { methd: "squash" } } }).success).toBe(false);
  });

  it("still accept what an older file has: the top-level sla, evidence.retention_days, policy.auto_merge, and an unknown key in evidence", () => {
    expect(bad({ sla: { cycle: "3d" }, evidence: { retention_days: 0, somethingNew: true }, policy: { auto_merge: "low" } }).success).toBe(true);
  });
});

describe("build.backoff_minutes", () => {
  it("must start at one minute or more: a zero low bound could spin a rate-limited card", () => {
    expect(LunaConfig.safeParse({ build: { backoff_minutes: [0, 30] } }).success).toBe(false);
    expect(LunaConfig.safeParse({ build: { backoff_minutes: [0.5, 30] } }).success).toBe(false);
    expect(LunaConfig.safeParse({ build: { backoff_minutes: [1, 30] } }).success).toBe(true);
  });
});

describe("the conversation section", () => {
  it("defaults to no channel, no unattended post, a 90 second debounce and a 24 hour draft", () => {
    expect(FACTORY_DEFAULTS.conversation).toEqual({ channels: [], auto: "off", debounce_seconds: 90, draft_expiry_hours: 24, confidence: 0.7, active_minutes: 10 });
    expect(factoryConfigOf({ conversation: { channels: ["C0123ABC"] } }).conversation).toMatchObject({ channels: ["C0123ABC"], auto: "off", debounce_seconds: 90 });
  });
  it("accepts channel and DM ids only, and refuses an unknown key, a long list and a value out of range", () => {
    const ok = (conversation: unknown) => LunaConfig.safeParse({ conversation }).success;
    expect(ok({ channels: ["C0123ABC", "G0123ABC", "D0123ABC"], auto: "on", debounce_seconds: 0, draft_expiry_hours: 168, confidence: 0.5, active_minutes: 1440 })).toBe(true);
    expect(ok({ channels: ["general"] })).toBe(false);
    expect(ok({ channels: ["c0123abc"] })).toBe(false);
    expect(ok({ channels: Array.from({ length: 51 }, (_, i) => `C${String(i).padStart(5, "0")}`) })).toBe(false);
    expect(ok({ nope: 1 })).toBe(false);
    expect(ok({ debounce_seconds: 3601 })).toBe(false);
    expect(ok({ draft_expiry_hours: 0 })).toBe(false);
    expect(ok({ draft_expiry_hours: 169 })).toBe(false);
    expect(ok({ confidence: 1.5 })).toBe(false);
    expect(ok({ active_minutes: 1441 })).toBe(false);
    expect(ok({ auto: "maybe" })).toBe(false);
  });
  it("lists all six keys as consumed by wave 17", () => {
    for (const key of ["channels", "auto", "debounce_seconds", "draft_expiry_hours", "confidence", "active_minutes"]) expect(CONSUMED_FROM[`conversation.${key}`]).toBe(17);
  });
});

describe("the sandbox's egress and install sections", () => {
  const ok = (raw: unknown) => LunaConfig.safeParse(raw);
  it("default to no extra hosts, registries always, an install that runs with scripts off", () => {
    expect(FACTORY_DEFAULTS.sandbox).toMatchObject({ cpu: 2, memory_gb: 4, keep_hours: 24, egress: { allow: [], registries: "always" }, install: { run: "on", scripts: "off" } });
    for (const key of ["sandbox.egress.allow", "sandbox.egress.registries", "sandbox.install.run", "sandbox.install.scripts"]) expect(CONSUMED_FROM[key], key).toBe(11);
    expect(CONSUMED_FROM["sandbox.egress"]).toBeUndefined();
    expect(factoryConfigOf({ sandbox: { egress: { allow: ["docs.example.com"] } } }).sandbox.egress).toEqual({ allow: ["docs.example.com"], registries: "always" });
  });

  it("take a repository's allow list and modes, and refuse a bad entry naming it", () => {
    expect(ok({ sandbox: { egress: { allow: ["docs.example.com", "*.cdn.example.com:443"], registries: "install" }, install: { run: "off", scripts: "on" } } }).success).toBe(true);
    const bad = ok({ sandbox: { egress: { allow: ["good.example.com", "1.2.3.4"] } } });
    expect(bad.success).toBe(false);
    if (!bad.success) expect(JSON.stringify(bad.error.issues)).toContain("1.2.3.4");
    expect(ok({ sandbox: { egress: { allow: Array.from({ length: 51 }, (_, i) => `h${i}.example.com`) } } }).success).toBe(false);
    expect(ok({ sandbox: { egress: { registries: "sometimes" } } }).success).toBe(false);
    expect(ok({ sandbox: { egress: { nope: 1 } } }).success).toBe(false);
    expect(ok({ sandbox: { install: { scripts: "yes" } } }).success).toBe(false);
  });
});

describe("the e2e app, its seed and its preview", () => {
  const ok = (raw: unknown) => LunaConfig.safeParse(raw);
  it("default the start's port, readiness path and timeout, an empty seed and a fifteen-minute deploy", () => {
    expect(FACTORY_DEFAULTS.verify.e2e).toEqual({
      deploy: { command: null, url_pattern: null, health_check: "/", timeout_minutes: 15, secrets: [] },
      start: { command: null, port: 3000, ready: "/", ready_timeout_s: 120, secrets: [] },
      seed: { command: null, secrets: [] },
    });
    for (const key of ["verify.e2e.start.command", "verify.e2e.start.port", "verify.e2e.start.ready", "verify.e2e.start.ready_timeout_s", "verify.e2e.start.secrets", "verify.e2e.seed.command", "verify.e2e.seed.secrets", "verify.e2e.deploy.command", "verify.e2e.deploy.url_pattern", "verify.e2e.deploy.health_check", "verify.e2e.deploy.timeout_minutes", "verify.e2e.deploy.secrets"]) {
      expect(CONSUMED_FROM[key], key).toBe(11);
    }
  });

  it("merge a repository's start over the defaults, and a bare `start:` keeps them", () => {
    expect(factoryConfigOf({ verify: { e2e: { start: { command: "npm start", port: 4000 } } } }).verify.e2e.start).toEqual({ command: "npm start", port: 4000, ready: "/", ready_timeout_s: 120, secrets: [] });
    expect(factoryConfigOf({ verify: { e2e: { start: null, deploy: null } } }).verify.e2e).toEqual(FACTORY_DEFAULTS.verify.e2e);
  });

  it("range-check the port, the readiness path and timeout, the health check and the deploy timeout", () => {
    const start = (s: unknown) => ok({ verify: { e2e: { start: s } } }).success;
    expect(start({ command: "x", port: 1 })).toBe(true);
    expect(start({ port: 0 })).toBe(false);
    expect(start({ port: 65536 })).toBe(false);
    expect(start({ ready: "health" })).toBe(false);
    expect(start({ ready: "/healthz" })).toBe(true);
    expect(start({ ready_timeout_s: 0 })).toBe(false);
    expect(start({ ready_timeout_s: 901 })).toBe(false);
    expect(ok({ verify: { e2e: { deploy: { health_check: "up" } } } }).success).toBe(false);
    expect(ok({ verify: { e2e: { deploy: { timeout_minutes: 0 } } } }).success).toBe(false);
  });

  it("take a url_pattern only as the plan allows", () => {
    expect(ok({ verify: { e2e: { deploy: { url_pattern: "https://{branch}.preview.example.com" } } } }).success).toBe(true);
    expect(ok({ verify: { e2e: { deploy: { url_pattern: "http://{branch}.example.com" } } } }).success).toBe(false);
    expect(ok({ verify: { e2e: { deploy: { url_pattern: "https://u@{branch}.example.com" } } } }).success).toBe(false);
  });

  it("take secret names on the start, the seed, the deploy and a check, refusing a reserved or malformed one", () => {
    expect(ok({ verify: { e2e: { start: { secrets: ["APP_KEY"] }, seed: { command: "x", secrets: ["SEED_KEY"] }, deploy: { secrets: ["DEPLOY_TOKEN"] } } }, checks: [{ name: "t", run: "x", secrets: ["DB_URL"] }] }).success).toBe(true);
    expect(ok({ verify: { e2e: { start: { secrets: ["ANTHROPIC_API_KEY"] } } } }).success).toBe(false);
    expect(ok({ verify: { e2e: { seed: { secrets: ["lower"] } } } }).success).toBe(false);
    expect(ok({ checks: [{ name: "t", run: "x", secrets: ["GIT_DIR"] }] }).success).toBe(false);
    expect(ok({ checks: [{ name: "t", run: "x", secrets: Array.from({ length: 11 }, (_, i) => `SECRET_${i}`) }] }).success).toBe(false);
  });
});

describe("the design section", () => {
  it("takes servers narrowed by tool, and off", () => {
    expect(LunaConfig.parse({ design: { servers: { figma: { tools: ["get_design_context"] } } } }).design).toEqual({ servers: { figma: { tools: ["get_design_context"] } } });
    expect(LunaConfig.parse({ design: "off" }).design).toBe("off");
  });
  it("refuses anything else", () => {
    expect(LunaConfig.safeParse({ design: "on" }).success).toBe(false);
    expect(LunaConfig.safeParse({ design: { servers: { figma: { tools: "all" } } } }).success).toBe(false);
  });
});

describe("DesignConfig (phase 2)", () => {
  it("takes the figma fallback, the budget and the accessibility level and mode beside the servers", () => {
    const parsed = DesignConfig.parse({ servers: { figma: { tools: ["get_design_context"] } }, figma: { file: "AbCdEf0123456789", page: "Checkout" }, budget: { max_tokens: 500_000, max_minutes: 30 }, a11y: { level: "AAA", mode: "advisory" } });
    expect(parsed).toMatchObject({ figma: { file: "AbCdEf0123456789" }, a11y: { level: "AAA", mode: "advisory" } });
    expect(DesignConfig.parse("off")).toBe("off");
    expect(DesignConfig.parse({ servers: { figma: {} } })).toEqual({ servers: { figma: {} } });
  });
  it("refuses a level or a mode it does not know, and a budget over its cap", () => {
    expect(DesignConfig.safeParse({ a11y: { level: "A" } }).success).toBe(false);
    expect(DesignConfig.safeParse({ a11y: { mode: "warn" } }).success).toBe(false);
    expect(DesignConfig.safeParse({ budget: { max_tokens: 50_000_000 } }).success).toBe(false);
  });
  it("refuses a design budget of 0 and points to `design: off`; an unset limit is still no limit", () => {
    for (const budget of [{ max_tokens: 0 }, { max_minutes: 0 }]) {
      const parsed = DesignConfig.safeParse({ budget });
      expect(parsed.success).toBe(false);
      expect(parsed.error?.issues[0]?.message).toContain("design: off");
    }
    expect(DesignConfig.safeParse({ budget: { max_tokens: 1 } }).success).toBe(true);
    expect(DesignConfig.parse({ budget: {} })).toEqual({ budget: {} });
  });
  it("fills the defaults: 1M tokens and 45 minutes a card, WCAG AA as a gate", () => {
    expect(designSettings(undefined)).toEqual({ off: false, figma: null, budget: { max_tokens: 1_000_000, max_minutes: 45 }, a11y: { level: "AA", mode: "gate" } });
    expect(designSettings({ budget: { max_minutes: 10 } }).budget).toEqual({ max_tokens: 1_000_000, max_minutes: 10 });
    expect(designSettings("off").off).toBe(true);
  });
});

describe("the guard a repository asks for", () => {
  it("is unset by default, read from wave 21, and a repository's value wins", () => {
    expect(FACTORY_DEFAULTS.sandbox.guard).toBeUndefined();
    for (const key of ["sandbox.guard.trusted", "sandbox.guard.untrusted", "sandbox.guard.block_severity"]) expect(CONSUMED_FROM[key], key).toBe(21);
    expect(factoryConfigOf({ sandbox: { guard: { untrusted: "block" } } }).sandbox.guard).toEqual({ untrusted: "block" });
  });

  it("is accepted in a luna.yaml, and a bad value or an unknown key under it is refused", () => {
    expect(LunaConfig.safeParse({ sandbox: { guard: { trusted: "log", untrusted: "block", block_severity: "medium" } } }).success).toBe(true);
    expect(LunaConfig.safeParse({ sandbox: { guard: { trusted: "warn" } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ sandbox: { guard: { mode: "block" } } }).success).toBe(false);
  });
});
