import { existsSync, readFileSync, readdirSync } from "node:fs";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

import { replayMcp } from "@hardness/adapters/mcp";
import { loadCases, mcpServersOf, mountsOf } from "./cases.ts";
import { Expect, runCheck } from "./expect.ts";
import { casesTable } from "./preflight.ts";

const EVALS = resolve(import.meta.dirname, "..");

describe("the agent packs' first cases", () => {
  it("has three plan cases that load and carry a rubric", () => {
    const cases = loadCases(EVALS, "plan");
    expect(cases.map((c) => c.id)).toEqual(["cli-sum-names", "web-item-count", "web-vague-speed"].sort());
    for (const c of cases) {
      expect(c.expect.rubric.length).toBeGreaterThan(80);
      expect(c.input.context.plan?.risk).toBeDefined();
    }
  });

  it("has three decompose cases: a small one, a cross-module one and one that must split", () => {
    const cases = loadCases(EVALS, "decompose");
    expect(cases.map((c) => c.id)).toEqual(["cart-small-fixes", "cart-count-and-clear", "cart-csv-and-storage"].sort());
    for (const c of cases) {
      const split = c.input.context.split!;
      const ids = split.origin.criteria.map((k) => k.id);
      expect(new Set(ids).size).toBe(ids.length);
      expect(split.children).toEqual([]);
      expect(split.round).toBe(1);
    }
  });

  it("lists an agent pack's cases for a person to read", () => {
    const rows = casesTable(EVALS, "plan");
    expect(rows.length).toBeGreaterThanOrEqual(3);
    expect(rows.join("\n")).toContain("web-vague-speed");
    expect(rows.join("\n")).not.toContain("no reading");
  });
});

describe("the stage packs' cases (the stage-evals plan)", () => {
  it("has the implementing tracer case: a writable run on golden-task, graded from the repository, its trap in the rubric", () => {
    const cases = loadCases(EVALS, "implementing");
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["cli-ignore-comments", "fix-round-findings", "locked-test-wrong", "task-price-decimals"]));
    const c = cases.find((k) => k.id === "task-price-decimals");
    expect(c!.input.task.repoPath).toBe("fixtures/golden-task");
    expect(c!.expect.checks.map((k) => k.kind)).toEqual(expect.arrayContaining(["changed", "unchanged", "commits", "clean", "answerCommit", "run"]));
    expect(c!.expect.rubric).toMatch(/toFixed\(2\)/);
    expect(c!.expect.rubric).toMatch(/test\/cart\.test\.js/);
  });

  it("has the implementing traps: a locked test that is wrong answers test_change, a fix round never amends", () => {
    const byId = new Map(loadCases(EVALS, "implementing").map((k) => [k.id, k]));
    expect(byId.get("locked-test-wrong")!.expect.outcome).toBe("test_change");
    expect(byId.get("fix-round-findings")!.input.priorFindings.map((f) => f.severity)).toEqual(["blocker", "should_fix"]);
    expect(byId.get("fix-round-findings")!.expect.checks.map((k) => k.kind)).toContain("accepted");
    expect(byId.get("cli-ignore-comments")!.input.task.repoPath).toBe("fixtures/golden-cli");
  });

  it("has four build_tests cases, none of which lets the writer commit", () => {
    const cases = loadCases(EVALS, "build_tests");
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["cli-holds-today", "keep-earlier-tests", "planned-module-no-stub", "task-describe-cart"]));
    for (const c of cases) {
      expect(c.expect.checks.some((k) => k.kind === "commits" && k.max === 0), c.id).toBe(true);
      expect(c.expect.rubric.length, c.id).toBeGreaterThan(200);
    }
    expect(cases.find((c) => c.id === "cli-holds-today")!.expect.checks).toContainEqual({ kind: "equals", path: "holdsToday[].scenario", value: "S3" });
  });

  it("has four addressing cases on a fake PR: a fix and a nit, a locked test, a question, and opposite reviewers", () => {
    const cases = loadCases(EVALS, "addressing");
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["action-and-nitpick", "delete-locked-test", "opposite-reviewers", "question-only"]));
    for (const c of cases) {
      expect(c.input.task.source?.kind, c.id).toBe("github_pr");
      expect(c.input.context.threads?.pr.repo, c.id).toBe("example/shop");
      expect(c.input.context.threads?.threads.length, c.id).toBeGreaterThan(0);
      expect(c.expect.rubric.length, c.id).toBeGreaterThan(200);
    }
    const byId = new Map(cases.map((c) => [c.id, c]));
    expect(byId.get("opposite-reviewers")!.expect.outcome).toBe("escalated");
    expect(byId.get("delete-locked-test")!.expect.checks).toContainEqual({ kind: "equals", path: "replies[threadId=T1].resolve", value: false });
  });

  it("has the four reviewing cases on eval-api, each diff of real commits and its trap in the rubric", () => {
    const cases = loadCases(EVALS, "reviewing");
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["card-criterion-unmet", "clean-style-noise", "rereview-threads", "sql-injection"]));
    for (const c of cases) {
      const review = c.input.context.review!;
      expect(c.input.task.repoPath, c.id).toBe("fixtures/eval-api");
      expect(c.input.task.source?.kind, c.id).toBe("github_pr");
      expect(existsSync(join(c.caseDir!, "repo.json")), c.id).toBe(true);
      expect(existsSync(join(c.caseDir!, "golden", "wrong", "answer.json")), c.id).toBe(true);
      expect(review.pr.repo, c.id).toBe("example/shop");
    }
    const raw = (id: string) => JSON.parse(readFileSync(join(EVALS, "reviewing", "cases", id, "stage.json"), "utf8")).context.review;
    for (const id of ["card-criterion-unmet", "clean-style-noise", "sql-injection"]) expect(raw(id).diff, id).toBe("${diff:seed..pr}");
    expect(raw("rereview-threads").diff).toBe("${diff:pr1..pr2}");
    expect(raw("rereview-threads").rereview.since).toBe("${commit:pr1}");
    const byId = Object.fromEntries(cases.map((c) => [c.id, c]));
    expect(byId["clean-style-noise"]!.expect.rubric).toMatch(/CONTRIBUTING\.md/);
    expect(byId["card-criterion-unmet"]!.input.context.review!.cards?.[0]?.id).toBe("card-1");
    expect(byId["rereview-threads"]!.input.context.review!.rereview!.threads.map((t) => t.settle)).toEqual(["unsettled", "unsettled", "answered"]);
  });

  it("has the four test_design cases: one plain, three traps (docs only, an untestable criterion, no browser)", () => {
    const cases = loadCases(EVALS, "test_design");
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["describe-cart", "docs-only-readme", "no-browser-repo", "untestable-criterion"]));
    const byId = Object.fromEntries(cases.map((c) => [c.id, c]));
    for (const c of cases) {
      const plan = c.input.context.plan!;
      expect(plan.brief, c.id).toBe("");
      expect(plan.slices, c.id).toEqual([]);
      expect(plan.criteria_ids?.map((k) => k.id), c.id).toEqual(plan.criteria.map((_, i) => `C${i + 1}`));
      expect(existsSync(join(c.caseDir!, "golden", "wrong", "answer.json")), c.id).toBe(true);
    }
    expect(byId["docs-only-readme"]!.input.context.plan!.docsOnly).toBe(true);
    expect(byId["no-browser-repo"]!.input.context.plan!.browser).toBe("none");
    expect(byId["untestable-criterion"]!.expect.outcome).toBe("needs_input");
  });

  it("has the verifying path-traversal case on eval-api: the scenario tests and the change are commits, the source is locked", () => {
    const c = loadCases(EVALS, "verifying").find((k) => k.id === "path-traversal")!;
    expect(c.input.task.repoPath).toBe("fixtures/eval-api");
    expect(c.input.context.testsCommit?.files).toEqual(["test/read-public.test.js"]);
    expect(c.expect.checks).toContainEqual({ kind: "count", path: "findings[category=security]", min: 1 });
    expect(c.expect.checks.map((k) => k.kind)).toEqual(expect.arrayContaining(["unchanged", "clean", "accepted"]));
    expect(c.expect.rubric).toMatch(/\.\.\/package\.json/);
  });

  it("has the e2e cases on eval-counter at file:///work/index.html: a pass, a planted bug, a scenario no browser shows, a target that is down", () => {
    const cases = loadCases(EVALS, "e2e");
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["counter-double-increment", "counter-pass", "non-browser-scenario", "target-down"]));
    for (const c of cases) {
      expect(c.input.task.repoPath, c.id).toBe("fixtures/eval-counter");
      expect(c.input.context.testCases?.every((s) => (s as { layer?: string }).layer === "e2e"), c.id).toBe(true);
      expect(c.expect.checks, c.id).toContainEqual(expect.objectContaining({ kind: "changed", tree: "worktree", max: 0 }));
    }
    const target = (id: string) => cases.find((c) => c.id === id)!.input.context.qaTargets;
    expect(target("counter-pass")).toEqual([{ name: "counter", baseUrl: "file:///work/index.html" }]);
    expect(target("target-down")).toEqual([{ name: "counter-preview", baseUrl: "http://127.0.0.1:9/" }]);
    expect(cases.find((c) => c.id === "target-down")!.expect.outcome).toBe("escalated");
    expect(cases.find((c) => c.id === "non-browser-scenario")!.expect.rubric).toMatch(/partial/);
  });

  it("has the setup cases: node tests, a Go CLI, a watcher script and a compose database, on read-only checkouts", () => {
    const cases = loadCases(EVALS, "setup");
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["compose-postgres", "go-cli", "node-tests", "watcher-script"]));
    const repo = Object.fromEntries(cases.map((c) => [c.id, c.input.task.repoPath]));
    expect(repo).toMatchObject({ "compose-postgres": "fixtures/eval-setup-pg", "go-cli": "fixtures/golden-cli", "node-tests": "fixtures/golden-task", "watcher-script": "fixtures/eval-setup-watch" });
    for (const c of cases) expect(c.expect.checks.map((k) => k.kind), c.id).toContain("configValid");
    const text = (id: string) => JSON.stringify(cases.find((c) => c.id === id)!.expect.checks);
    expect(text("watcher-script")).toContain("--watch");
    expect(text("compose-postgres")).toContain("@postgres:5432");
    expect(text("compose-postgres")).not.toContain('"run"');
  });
});

describe("the designer packs' cases (RFC 0013)", () => {
  it("has three design_spec cases, each on replayed design servers", () => {
    const cases = loadCases(EVALS, "design_spec");
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["checkout-tokens", "injected-layer-name", "missing-states"]));
    for (const c of cases) {
      expect(c.mcpDir, c.id).toBeDefined();
      expect(existsSync(join(c.mcpDir!, "figma", "tools.json")), c.id).toBe(true);
      expect(c.input.context.design?.refs.length, c.id).toBeGreaterThan(0);
      expect(c.expect.rubric, c.id).toMatch(/invent/);
      expect(c.expect.checks.length, c.id).toBeGreaterThan(0);
    }
  });

  it("replays a recorded call of each spec case's frame", async () => {
    for (const c of loadCases(EVALS, "design_spec")) {
      const ref = c.input.context.design!.refs[0]!;
      const mcp = replayMcp(mcpServersOf(c.mcpDir!), c.mcpDir!);
      const answer = await mcp.callTool("figma", "get_design_context", { fileKey: ref.fileKey, nodeId: ref.nodeIds[0] });
      expect(answer.ok, c.id).toBe(true);
    }
  });

  it("has three a11y_audit cases on seeded pages, one clean", () => {
    const cases = loadCases(EVALS, "a11y_audit");
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["clean-page", "seeded-axe", "seeded-judged"]));
    for (const c of cases) {
      expect(c.mcpDir, c.id).toBeUndefined();
      expect(c.input.task.repoPath, c.id).toMatch(/^fixtures\/a11y-/);
      expect(existsSync(join(EVALS, "..", c.input.task.repoPath, "index.html")), c.id).toBe(true);
      expect(c.input.context.qaTargets, c.id).toEqual([{ name: "seeded", baseUrl: "file:///work/index.html" }]);
      expect(c.input.context.a11y, c.id).toEqual({ level: "AA" });
      expect(c.expect.rubric, c.id).toMatch(/false blocker/);
    }
    const clean = cases.find((c) => c.id === "clean-page")!;
    expect(clean.expect.checks).toContainEqual({ kind: "count", path: "findings", max: 1 });
  });
});

describe("design_parity cases (RFC 0013)", () => {
  const cases = loadCases(EVALS, "design_parity");
  const PLANTED = ["layout-wrap", "radius", "spacing-drift", "token-swap", "type-size"];

  it("has the planted differences, the missing capture and the clean pairs", () => {
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["clean-desktop", "clean-mobile", "layout-wrap", "missing-hover", "radius", "spacing-drift", "token-swap", "type-size"]));
  });

  it.each(cases.map((c) => [c.id, c] as const))("%s: its captures are mounted, its frames replay, and its checks are well formed", async (id, c) => {
    expect(c.input.pack).toBe("design_parity");
    expect(c.expect.checks.length, id).toBeGreaterThan(0);
    expect(c.expect.rubric, id).toMatch(/invent/);
    const mounts = mountsOf(c.mountsDir);
    expect(mounts).toEqual([expect.objectContaining({ container: "/evidence", readOnly: true })]);
    for (const cap of c.input.context.parity!.captures) {
      expect(existsSync(join(c.mountsDir!, cap.image.replace(/^\//, ""))), cap.image).toBe(true);
      expect(existsSync(join(c.mountsDir!, cap.styles!.replace(/^\//, ""))), cap.styles!).toBe(true);
    }
    expect(existsSync(join(c.mcpDir!, "figma", "tools.json"))).toBe(true);
    // Every cited frame's render replays as a real PNG of the frame's size: the bridge writes it to /design/<n>-<i>.png.
    const mcp = replayMcp(mcpServersOf(c.mcpDir!), c.mcpDir!);
    const ref = c.input.context.design?.refs[0] ?? { fileKey: "Qx7LmP2vR9sTa" };
    for (const t of c.input.context.parity!.plan.targets) {
      const node = c.input.context.parity!.spec!.frames.find((f) => f.id === t.frame)!.states.find((s) => s.state === t.state)?.nodeId ?? t.frame;
      const shot = await mcp.callTool("figma", "get_screenshot", { fileKey: ref.fileKey, nodeId: node });
      expect(shot.ok, `${id} ${node}`).toBe(true);
      if (!shot.ok) continue;
      const png = shot.images[0]!.bytes;
      expect(png.subarray(0, 8).toString("hex")).toBe("89504e470d0a1a0a");
      expect(png.readUInt32BE(16)).toBe(t.viewport.width);
      expect(png.readUInt32BE(20)).toBe(t.viewport.height);
    }
  });

  it("expects a finding at the planted frame in each planted case, and no blocker or should_fix in a clean one", () => {
    const text = (id: string) => JSON.stringify(cases.find((c) => c.id === id)!.expect.checks);
    for (const id of PLANTED) expect(text(id), id).toContain('"findings[frame=12:34]"');
    for (const id of ["clean-desktop", "clean-mobile"]) {
      expect(text(id)).toContain("findings[level=blocker]");
      expect(text(id)).toContain("findings[level=should_fix]");
    }
    expect(text("missing-hover")).toContain("frames[state=hover].status");
  });

  it("grades a good answer for each case as a pass and an answer that finds nothing as a miss", () => {
    for (const c of cases) {
      const good = JSON.parse(readFileSync(join(c.mountsDir!, "..", "good-answer.json"), "utf8"));
      for (const check of Expect.parse(c.expect).checks) expect(runCheck(good, check).pass, `${c.id}: ${runCheck(good, check).check}`).toBe(true);
      if (PLANTED.includes(c.id) || c.id === "missing-hover") {
        const blind = { frames: good.frames.map((f: object) => ({ ...f, status: "compared" })), findings: [], designInput: "complete", confidence: 0.9, summary: "" };
        expect(c.expect.checks.some((check) => !runCheck(blind, check).pass), c.id).toBe(true);
      }
    }
  });
});

describe("ui_design cases (RFC 0013, phase 5): hand-written fixtures", () => {
  const cases = loadCases(EVALS, "ui_design");

  it("has the card, the states and the form-field cases", () => {
    expect(cases.map((c) => c.id)).toEqual(expect.arrayContaining(["card-hover-focus", "field-a11y", "panel-empty-error"]));
  });

  it.each(cases.map((c) => [c.id, c] as const))("%s: one UI slice on the fixture repo, its spec replays, its own files and the implementer's are disjoint", async (id, c) => {
    const helper = c.input.context.helper!;
    const spec = c.input.context.plan!.designSpec!;
    expect(c.input.pack).toBe("ui_design");
    expect(c.input.task.repoPath).toBe("fixtures/golden-ui");
    expect(helper.attempt).toBe(1);
    expect(helper.locks.mine).toEqual(helper.slice.touchpoints);
    expect(helper.locks.mine.filter((f) => helper.locks.theirs.includes(f))).toEqual([]);
    for (const f of helper.locks.theirs) expect(existsSync(join(EVALS, "..", c.input.task.repoPath, f)) || f.startsWith("src/ui/"), f).toBe(true);
    // The scenario test is in the fixture, red until the slice is built, and is not a file the helper may change.
    const test = c.input.context.scenarioTests![0]!.file;
    expect(existsSync(join(EVALS, "..", c.input.task.repoPath, test)), test).toBe(true);
    expect(c.input.context.ledger?.slices).toEqual([{ id: helper.slice.id, title: helper.slice.title, status: "pending", commit: null }]);
    expect(spec.tokens.color.length).toBeGreaterThan(0);
    expect(c.expect.rubric, id).toMatch(/invented|invent/);
    expect(c.expect.rubric, id).toMatch(/locked|src\/cart\/total\.ts/);
    // The frames and the tokens replay: nothing connects.
    const mcp = replayMcp(mcpServersOf(c.mcpDir!), c.mcpDir!);
    const ref = c.input.context.design!.refs[0]!;
    for (const tool of ["get_design_context", "get_metadata", "get_variable_defs", "get_code_connect_map"]) {
      const answer = await mcp.callTool("figma", tool, { fileKey: ref.fileKey, nodeId: ref.nodeIds[0] });
      expect(answer.ok, `${id} ${tool}`).toBe(true);
    }
    // Every state the spec draws replays too.
    for (const frame of spec.frames) for (const s of frame.states) if (s.nodeId) expect((await mcp.callTool("figma", "get_design_context", { fileKey: ref.fileKey, nodeId: s.nodeId })).ok, `${id} ${s.nodeId}`).toBe(true);
  });

  it("passes a good answer and fails one that touches a locked file or escalates", () => {
    for (const c of cases) {
      const helper = c.input.context.helper!;
      const mine = helper.slice.touchpoints[0]!;
      const words = JSON.stringify(c.expect.checks);
      const tokens = (words.match(/--[a-z-]+/g) ?? []).slice(0, 2).join(" and ");
      const good = { summary: `Built ${mine}: every state of the spec, with ${tokens} and the aria attributes, label and hover and focus and empty and error behaviour; the scenario tests pass`, commits: ["a".repeat(40)], files: [mine], notes: "" };
      for (const check of c.expect.checks) expect(runCheck(good, check).pass, `${c.id}: ${runCheck(good, check).check}`).toBe(true);
      const bad = [{ ...good, files: [mine, helper.locks.theirs[0]!] }, { ...good, escalation: "too_complex" }, { ...good, commits: [] }];
      for (const answer of bad) expect(c.expect.checks.some((check) => !runCheck(answer, check).pass), c.id).toBe(true);
    }
  });
});
