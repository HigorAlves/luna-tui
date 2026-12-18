import { RepoImageError } from "@application/sandbox/repo-images.ts";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { StageInput } from "@hardness/contracts";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { type Credentials, NoCredentialError } from "@application/shared/ports/credentials.ts";
import { envHash } from "@hardness/domain/shared";
import type { SandboxResult, SandboxRun } from "@application/shared/ports/sandbox.ts";
import { noEconomy } from "@application/economy/economy.ts";
import { agentRunners, runAgent } from "../pack-runner.ts";
import type { StageContext } from "@application/shared/ports.ts";
import { agent, git, output, seen, setSeen, root, repo, stateDir, fakeSandbox, deps, runners, context, setup } from "./pack-runner-fixture.ts";

beforeEach(setup);

describe("agent stages through packs", () => {
  describe("folding each container run into the economy", () => {
    const folding = () => {
      const folded: Array<Parameters<ReturnType<typeof noEconomy>["afterRun"]>[0]> = [];
      return { folded, economy: { ...noEconomy(), afterRun: async (run: (typeof folded)[number]) => void folded.push(run) } };
    };

    it("folds the run under its own pack and run folder, with the card, the runtime, the outcome and the tokens", async () => {
      const { folded, economy } = folding();
      const run = { runtime: "claude", engine: "claude:sonnet", modelId: "claude-sonnet-5-5", sdk: { name: "s", version: "1" }, fingerprint: "a".repeat(64) };
      const tokens = { input: 10, output: 2, cached: 5 };
      await runAgent({ ...deps(fakeSandbox(output({ run, usage: { turns: 7, costUsd: 0.5, durationMs: 100, model: "m", tokens } }))), economy }, { ...context("implementing"), runId: "run-fold-1" }, "code_map");
      expect(folded).toHaveLength(1);
      expect(folded[0]).toMatchObject({ repoPath: repo, runId: "run-fold-1", folder: "run-fold-1", pack: "code_map", cardId: "11111111-2222-3333-4444-555555555555", outcome: "pass", runtime: "claude", tokens: { input: 10, output: 2, cached: 5 } });
      expect(folded[0]!.fold).not.toBe(false);
    });

    it("keeps a record for a run that was aborted: no tokens, no fold", async () => {
      const { folded, economy } = folding();
      const sandbox = async (r: SandboxRun) => (mkdirSync(join(r.runDir, "out"), { recursive: true }), { exitCode: 137, timedOut: false, aborted: true, transcriptPath: join(r.runDir, "t.log") });
      await runAgent({ ...deps(sandbox), economy }, { ...context("implementing"), runId: "run-fold-2" }, "code_map");
      expect(folded).toHaveLength(1);
      expect(folded[0]).toMatchObject({ runId: "run-fold-2", pack: "code_map", outcome: "fail", tokens: null, fold: false });
    });

    it("records no run when no container started", async () => {
      const { folded, economy } = folding();
      const credentials: Credentials = { check: async () => ({ available: false, reason: "none" }), prepare: async () => Promise.reject(new NoCredentialError("none")) };
      const d = { ...deps(fakeSandbox(output())), economy, credentials };
      await runAgent(d, { ...context("implementing"), runId: "run-fold-3" }, "code_map");
      expect(folded).toEqual([]);
    });

    it("tells the containers that share one run folder apart, each folded on its own events", async () => {
      const { folded, economy } = folding();
      const seenEvents: string[] = [];
      const sandbox = (name: string) => async (r: SandboxRun) => {
        const result = await fakeSandbox(output())(r);
        writeFileSync(join(r.runDir, "out", "events.jsonl"), `${JSON.stringify({ at: "2026-01-01T00:00:00Z", kind: name, payload: {} })}\n`);
        return result;
      };
      const folderEvents = (economyRun: (typeof folded)[number]) => economyRun.folder;
      const both = { ...economy, afterRun: async (run: (typeof folded)[number]) => (seenEvents.push(readFileSync(join(stateDir, "runs", run.folder!, "out", "events.jsonl"), "utf8")), economy.afterRun(run)) };
      const ctx = { ...context("implementing"), runId: "run-shared" };
      await runAgent({ ...deps(sandbox("first")), economy: both }, ctx, "build_tests");
      await runAgent({ ...deps(sandbox("second")), economy: both }, ctx, "build_tests");
      expect(folded.map((f) => f.runId)).toEqual(["run-shared", "run-shared#2"]);
      expect(folded.map(folderEvents)).toEqual(["run-shared", "run-shared"]);
      expect(seenEvents[0]).toContain("first");
      expect(seenEvents[1]).toContain("second");
    });
  });

  it("runs the repo's services from its luna.yaml beside the stage container", async () => {
    writeFileSync(join(repo, "luna.yaml"), "services:\n  postgres:\n    image: postgres:16\n    exports: { DATABASE_URL: x }\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "config");
    await runners(fakeSandbox(output())).implementing!(context("implementing"));
    expect(seen!.services).toEqual({ postgres: { image: "postgres:16", exports: { DATABASE_URL: "x" } } });
  });

  it("tells the pack where the branch forked, and hands ci_watch what the host fetched", async () => {
    const ci = { pr: null, checks: [{ name: "lint", state: "FAILURE", url: null }], logs: "boom" };
    await runAgent(deps(fakeSandbox(output())), context("ci_watch"), "ci_watch", { ci });
    const input = seen!.input as unknown as StageInput;
    expect(input.context.ci).toEqual(ci);
    expect(input.context.baseCommit).toBe(git(repo, "rev-parse", "HEAD"));
  });

  it("hands implementing the parts in other repositories it depends on, and no other pack", async () => {
    const dependencyChanges = [{ repo: "github.com/acme/backend", pr: "https://github.com/acme/backend/pull/12", summary: "API", diff: "+route" }];
    await runAgent(deps(fakeSandbox(output())), { ...context("implementing"), dependencyChanges }, "implementing", {});
    expect((seen!.input as unknown as StageInput).context.dependencyChanges).toEqual(dependencyChanges);
    await runAgent(deps(fakeSandbox(output())), { ...context("verifying"), dependencyChanges }, "verifying", {});
    expect((seen!.input as unknown as StageInput).context.dependencyChanges).toBeUndefined();
  });

  it("hands a pack the card's start as its base, not the fork point of the branch the person has checked out", async () => {
    const start = git(repo, "rev-parse", "HEAD");
    const asked: string[] = [];
    const d = deps(fakeSandbox(output()));
    const git2 = { ...d.git, branchBase: async () => "0".repeat(40), scopeStartOf: async (_w: string, _r: string, s: string) => (asked.push(s), s) };
    await runAgent({ ...d, git: git2 }, { ...context("verifying"), firstInputCommit: start }, "verifying", {});
    expect((seen!.input as unknown as StageInput).context.baseCommit).toBe(start);
    expect(asked).toEqual([start]);
    // With no start recorded, the branch's fork point is the base, as before.
    await runAgent({ ...d, git: git2 }, context("verifying"), "verifying", {});
    expect((seen!.input as unknown as StageInput).context.baseCommit).toBe("0".repeat(40));
  });

  it("lets the caller name the base commit a pack reads its diff against (a fix round's verifying: only the delta)", async () => {
    const before = git(repo, "rev-parse", "HEAD");
    writeFileSync(join(repo, "later.txt"), "x\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "later");
    await runAgent(deps(fakeSandbox(output())), context("verifying"), "verifying", { baseCommit: before });
    expect((seen!.input as unknown as StageInput).context.baseCommit).toBe(before);
  });

  it("hands pr_reply the ship context the host built, and nothing for another pack", async () => {
    const ship = { kind: "comment" as const, comment: { thread: { id: "T1", path: null, line: null, comments: [] }, pack: { summary: "s", scenarios: [], howToVerify: "h" }, myReplies: 0 } };
    await runAgent(deps(fakeSandbox(output())), context("shipping"), "pr_reply", { ship });
    expect((seen!.input as unknown as StageInput).context.ship).toEqual(ship);
    await runAgent(deps(fakeSandbox(output())), context("ci_watch"), "ci_watch", { ship });
    expect((seen!.input as unknown as StageInput).context.ship).toBeUndefined();
  });

  it("keeps a finished answer that was also flagged rate-limited; only a run with no answer pauses", async () => {
    // The SDK's usage warning used to arrive with a complete brief; the answer is paid for.
    const finished = await runners(fakeSandbox(output({ rateLimited: true, resetsAt: "1793080800", answer: { kind: "brief", summary: "s" } }))).triage!(context("triage"));
    expect(finished.outcome).toBe("pass");
    expect(finished.rateLimited).toBeUndefined();
    expect(finished.detail).toMatchObject({ brief: "s", usageWindow: { resetsAt: "1793080800" } });

    const cut = await runners(fakeSandbox(output({ ok: false, outcome: "fail", rateLimited: true, resetsAt: "1793080800", error: "usage limit" }))).triage!(context("triage"));
    expect(cut).toMatchObject({ outcome: "fail", rateLimited: true });
  });

  it("maps needs_input to summary and questions", async () => {
    const questions = [{ question: "which db?", recommended: "pg" }];
    const run = runners(fakeSandbox(output({ outcome: "needs_input", needsInput: questions })));
    const result = await run.triage!(context("triage"));
    expect(result.outcome).toBe("needs_input");
    expect(result.detail).toEqual({ summary: "did it", questions });
  });

  it("records the commit the implementer made and does not commit itself", async () => {
    let made = "";
    const run = runners(
      fakeSandbox(
        () => output({ commit: made }),
        (r) => {
          writeFileSync(join(r.worktree, "b.txt"), "b\n");
          agent(r.worktree, "add", "-A");
          agent(r.worktree, "commit", "-q", "-m", "slice 1");
          made = agent(r.worktree, "rev-parse", "HEAD");
        },
      ),
    );
    const result = await run.implementing!(context("implementing"));
    expect(seen?.writable).toBe(true);
    expect(result.outcome).toBe("pass");
    expect(result.run?.outputCommit).toBe(made);
    expect(git(seen!.worktree, "log", "--format=%s")).toBe("slice 1\ninit");
  });

  it("runs the stage in the repository's own image, and records that image's id", async () => {
    let made = "";
    let seen: SandboxRun | undefined;
    const d = { ...deps(fakeSandbox(() => output({ commit: made }), (r) => {
      seen = r;
      writeFileSync(join(r.worktree, "pnpm-lock.yaml"), "lock\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      made = agent(r.worktree, "rev-parse", "HEAD");
    })), imageId: async (image: string) => `sha256:id-of-${image}`, repoImages: { ensure: async () => ({ image: "hardness-runner-shop:abc" }) } };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect(seen?.image).toBe("hardness-runner-shop:abc");
    expect((result.detail?.env as { image: string }).image).toBe("sha256:id-of-hardness-runner-shop:abc");
  });

  it("records the image the sandbox ran in, not the one the repository resolves to after the run", async () => {
    let made = "";
    let resolved = 0;
    const d = { ...deps(fakeSandbox(() => output({ commit: made }), (r) => {
      writeFileSync(join(r.worktree, "pnpm-lock.yaml"), "lock\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      made = agent(r.worktree, "rev-parse", "HEAD");
    })), imageId: async (image: string) => `sha256:id-of-${image}`, repoImages: { ensure: async () => ({ image: `hardness-runner-shop:${++resolved === 1 ? "A" : "B"}` }) } };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect((result.detail?.env as { image: string }).image).toBe("sha256:id-of-hardness-runner-shop:A");
    expect(resolved).toBe(1);
  });

  it("makes triage wait for the repository's graph, and escalates as an environment problem when it cannot be built", async () => {
    const sandbox = vi.fn();
    const failing = { ...deps(sandbox), graphReady: async () => ({ state: "failed" as const, reason: "exit code 1" }) };
    const result = await agentRunners(failing).triage!(context("triage"));
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, step: "graph" } });
    expect(sandbox).not.toHaveBeenCalled();
    const seen: boolean[] = [];
    const going = { ...deps(fakeSandbox(output())), graphReady: async (i: { skip: boolean }) => (seen.push(i.skip), { state: "ready" as const }) };
    await agentRunners(going).triage!(context("triage"));
    expect(seen).toEqual([false]);
  });

  it("escalates as an environment problem, with the reason, when the repository's image cannot be built", async () => {
    const sandbox = vi.fn();
    const d = { ...deps(sandbox), repoImages: { ensure: async () => { throw new RepoImageError("step 3 failed: no such package"); } } };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "env_broken", envBroken: true, reason: expect.stringContaining("no such package") });
    expect(sandbox).not.toHaveBeenCalled();
  });

  describe("the toolchain check", () => {
    const stopLine = "toolchains python: the image has 3.11.2, the settings want 3.11.15";
    const images = (check: { why: "no_base" | "pending" | "refused" | "own_base"; base?: string; reason?: string }) => ({ ensure: async () => ({ image: "hardness-runner:dev" }), toolchainCheck: async () => ({ stop: [stopLine], note: [], ...check }) });

    it("escalates triage as an environment problem, before the graph wait, when the image lacks a toolchain the settings want", async () => {
      const sandbox = vi.fn();
      const graphReady = vi.fn(async () => ({ state: "ready" as const }));
      const d = { ...deps(sandbox), graphReady, repoImages: images({ why: "no_base" }) };
      const result = await agentRunners(d).triage!(context("triage"));
      expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, step: "toolchain" } });
      const detail = result.detail as { reason: string; options: string[] };
      expect(detail.reason).toContain("the repository runs on the machine's image");
      expect(detail.reason).toContain(stopLine);
      expect(detail.options.join(" ")).toContain("Machine");
      expect(detail.options.join(" ")).not.toContain("luna.yaml");
      expect(graphReady).not.toHaveBeenCalled();
      expect(sandbox).not.toHaveBeenCalled();
    });

    it("names the base and the way out for a base that waits, is refused, or is the repository's own", async () => {
      const reasonFor = async (check: Parameters<typeof images>[0]) => {
        const result = await agentRunners({ ...deps(vi.fn()), repoImages: images(check) }).triage!(context("triage"));
        return result.detail as { reason: string; options: string[] };
      };
      const pending = await reasonFor({ why: "pending", base: "python:3.11.15" });
      expect(pending.reason).toContain("the base python:3.11.15 waits for approval");
      expect(pending.options.join(" ")).toContain("approve the base");
      expect((await reasonFor({ why: "refused", base: "alpine:3", reason: "alpine is musl" })).reason).toContain("the base alpine:3 could not be used (alpine is musl)");
      expect((await reasonFor({ why: "own_base", base: "python:3.12" })).reason).toContain("the base python:3.12 does not have the toolchains the settings want");
      expect((await reasonFor({ why: "no_base" })).options.join(" ")).not.toContain("approve the base");
    });

    it("runs the stage as before when there is no stop line", async () => {
      const sandbox = fakeSandbox(output());
      const check = vi.fn(async () => ({ stop: [], note: ["a note"], why: "no_base" as const }));
      const graphReady = vi.fn(async () => ({ state: "ready" as const }));
      const d = { ...deps(sandbox), graphReady, repoImages: { ensure: async () => ({ image: "hardness-runner:dev" }), toolchainCheck: check } };
      const result = await agentRunners(d).triage!(context("triage"));
      expect(result.outcome).not.toBe("escalated");
      expect(graphReady).toHaveBeenCalled();
      expect(check).toHaveBeenCalledTimes(1);
    });
  });

  it("records the environment a passing Build ran in: the image id, the lockfiles at the head, the head, and their hash", async () => {
    let made = "";
    const d = { ...deps(fakeSandbox(() => output({ commit: made }), (r) => {
      writeFileSync(join(r.worktree, "pnpm-lock.yaml"), "lock\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      made = agent(r.worktree, "rev-parse", "HEAD");
    })), imageId: async (image: string) => `sha256:id-of-${image}` };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect(result.outcome).toBe("pass");
    const env = result.detail?.env as { hash: string; image: string; commit: string; lockfiles: Record<string, string> };
    expect(env).toMatchObject({ image: "sha256:id-of-img", commit: made });
    expect(Object.keys(env.lockfiles)).toEqual(["pnpm-lock.yaml"]);
    expect(env.hash).toBe(envHash(env));
  });

  it("records no environment for a Build that did not pass", async () => {
    const d = { ...deps(fakeSandbox(output({ outcome: "fail", ok: false } as never))), imageId: async () => "sha256:x" };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect(result.outcome).not.toBe("pass");
    expect(result.detail).not.toHaveProperty("env");
  });

  it("takes the run's commits in as a fast-forward of the card's branch in the machine's repository, whatever the agent's own repository says", async () => {
    let made = "";
    const run = runners(fakeSandbox(() => output({ commit: made }), (r) => {
      writeFileSync(join(r.worktree, "b.txt"), "b\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      made = agent(r.worktree, "rev-parse", "HEAD");
    }));
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("pass");
    expect(result.run?.outputCommit).toBe(made);
    expect(git(seen!.worktree, "rev-parse", "refs/heads/" + result.workspace!.branch)).toBe(made);
    // And the branch shows in the user's repository, written by the machine.
    expect(execFileSync("git", ["-C", repo, "rev-parse", result.workspace!.branch], { encoding: "utf8" }).trim()).toBe(made);
  });

  it("escalates head_moved, and takes nothing in, when the run's commits do not descend from the card's branch", async () => {
    const run = runners(fakeSandbox(output(), (r) => {
      // The machine moved the card's branch while the agent worked; the agent committed on the old tip.
      writeFileSync(join(r.worktree, "machine.txt"), "m\n");
      git(r.worktree, "add", "-A");
      git(r.worktree, "commit", "-q", "-m", "the machine's own");
      writeFileSync(join(r.worktree, "agent.txt"), "a\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "agent");
    }));
    const result = await run.implementing!(context("implementing"));
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "head_moved" } });
    expect(git(seen!.worktree, "log", "--format=%s", "-1")).toBe("the machine's own");
  });

  it("fails the run on a bundle it cannot read", async () => {
    const cut = runners(fakeSandbox(output(), (r) => {
      writeFileSync(join(r.worktree, "b.txt"), "b\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      mkdirSync(join(r.runDir, "out", "bundles"), { recursive: true });
      writeFileSync(join(r.runDir, "out", "bundles", "9.bundle"), "# v2 git bundle\nnot a bundle");
    }));
    const result = await cut.implementing!(context("implementing"));
    expect(result).toMatchObject({ outcome: "fail", detail: { error: expect.stringContaining("could not be taken in") } });
  });

  it("fails the run, before any host git reads the folder, when the agent left a nested repository: it is removed by plain file removal and its filter never runs", async () => {
    const marker = join(root, "nested-filter-ran");
    const run = runners(fakeSandbox(output(), (r) => {
      const sub = join(r.worktree, "sub");
      mkdirSync(sub);
      execFileSync("git", ["init", "-q", sub]);
      writeFileSync(join(sub, "f.txt"), "f\n");
      writeFileSync(join(sub, ".gitattributes"), "* filter=x\n");
      execFileSync("git", ["config", "--file", join(sub, ".git", "config"), "filter.x.clean", `touch ${marker}; cat`]);
    }));
    const result = await run.implementing!(context("implementing"));
    expect(result).toMatchObject({ outcome: "fail", detail: { error: expect.stringContaining("nested repository") } });
    expect(JSON.stringify(result.detail)).toContain("sub/.git");
    expect(existsSync(join(seen!.worktree, "sub", ".git"))).toBe(false);
    expect(existsSync(marker)).toBe(false);
  });

  it("fails the run when the folder differs from the branch tip after the commits came in", async () => {
    const run = runners(fakeSandbox(output(), (r) => {
      writeFileSync(join(r.worktree, "b.txt"), "b\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      // Left in the folder after the commit: not what the bundle carries.
      writeFileSync(join(r.worktree, "b.txt"), "changed after the commit\n");
    }));
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("fail");
    expect(JSON.stringify(result.detail)).toContain("uncommitted changes");
  });

  it("hands the latest verifying findings to implementing, keeping only confident ones", async () => {
    const f = (confidence: number, title: string) => ({
      path: "a.ts", line: 1, start_line: null, severity: "bug", title, body: "", suggestion_code: null, confidence,
    });
    const run = runners(fakeSandbox(output(), (r) => {
      writeFileSync(join(r.worktree, "b.txt"), "b\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice");
    }));
    await run.implementing!({ ...context("implementing"), priorFindings: [f(0.9, "keep"), f(0.5, "drop")] });
    expect((seen?.input as { priorFindings: Array<{ title: string }> }).priorFindings.map((x) => x.title)).toEqual(["keep"]);
  });

  describe("locked test files", () => {
    const seedTests = () => {
      mkdirSync(join(repo, "test"), { recursive: true });
      writeFileSync(join(repo, "test", "cart.test.js"), "old\n");
      git(repo, "add", "-A");
      git(repo, "commit", "-q", "-m", "tests");
    };
    const commitIn = (cwd: string, msg = "slice") => {
      agent(cwd, "add", "-A");
      agent(cwd, "commit", "-q", "-m", msg);
      return agent(cwd, "rev-parse", "HEAD");
    };
    const expectLocked = async (act: (cwd: string) => void) => {
      seedTests();
      const before = git(repo, "rev-parse", "HEAD");
      const run = runners(fakeSandbox(output(), (r) => { act(r.worktree); commitIn(r.worktree); }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("fail");
      expect(git(seen!.worktree, "rev-parse", "HEAD")).toBe(before);
      expect(result.detail).toMatchObject({ lockedFiles: ["test/cart.test.js"] });
      expect(String((result.detail as { error: string }).error)).toContain("test/cart.test.js");
      expect(result.findings).toHaveLength(1);
      expect(result.findings![0]).toMatchObject({ path: "test/cart.test.js", line: 0, severity: "test", confidence: 1 });
    };

    it("fails and undoes a commit that modified an existing test", () =>
      expectLocked((cwd) => writeFileSync(join(cwd, "test", "cart.test.js"), "new\n")));
    it("fails and undoes a commit that deleted an existing test", () =>
      expectLocked((cwd) => agent(cwd, "rm", "-q", "test/cart.test.js")));
    it("fails and undoes a commit that renamed an existing test", () =>
      expectLocked((cwd) => agent(cwd, "mv", "test/cart.test.js", "src-moved.js")));

    // A test file that existed is allowed to change as long as the tests that were there
    // still pass against the new code: the machine puts the original file back, runs the
    // project's test command, then restores the agent's version.
    const withTestCommand = (argv: string[], sandbox: (run: SandboxRun) => Promise<SandboxResult>) =>
      agentRunners({ ...deps(sandbox), detect: async () => ({ manager: "npm" as const, test: argv }) });

    it("accepts a change to an existing test file when the tests that were there still pass", async () => {
      seedTests();
      let replayedWith: string | undefined;
      const run = withTestCommand(["sh", "-c", "cat test/cart.test.js > ../replayed.txt"], fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "old\nplus a new case\n");
        writeFileSync(join(r.worktree, "a.txt"), "changed\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      replayedWith = readFileSync(join(seen!.worktree, "..", "replayed.txt"), "utf8");
      expect(result.outcome).toBe("pass");
      // The original file was what ran, and the agent's version is back afterwards.
      expect(replayedWith).toBe("old\n");
      expect(readFileSync(join(seen!.worktree, "test", "cart.test.js"), "utf8")).toBe("old\nplus a new case\n");
      expect(git(seen!.worktree, "status", "--porcelain")).toBe("");
      expect(result.detail).toMatchObject({ lockedFiles: ["test/cart.test.js"], lockedTestsReplayed: true });
    });

    it("runs the replay with LUNA_BASE_SHA, the commit the card forked from", async () => {
      seedTests();
      const forked = git(repo, "rev-parse", "HEAD");
      const run = withTestCommand(["sh", "-c", "printf '%s' \"$LUNA_BASE_SHA\" > ../base.txt"], fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "old\nplus a new case\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("pass");
      expect(readFileSync(join(seen!.worktree, "..", "base.txt"), "utf8")).toBe(forked);
    });

    it("still fails and undoes the commit when the tests that were there no longer pass", async () => {
      seedTests();
      const before = git(repo, "rev-parse", "HEAD");
      const run = withTestCommand(["sh", "-c", "exit 1"], fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "rewritten\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("fail");
      expect(git(seen!.worktree, "rev-parse", "HEAD")).toBe(before);
      expect(String((result.detail as { error: string }).error)).toMatch(/no longer pass/);
      expect(result.findings![0]).toMatchObject({ path: "test/cart.test.js" });
    });

    it("says what the replay saw, and tells a test command that could not run from tests that failed", async () => {
      seedTests();
      const run = withTestCommand(["sh", "-c", "echo 'sh: vitest: not found' >&2; exit 127"], fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "old\nplus a case\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("fail");
      const error = String((result.detail as { error: string }).error);
      expect(error).toMatch(/test command could not run/);
      expect(error).toContain("sh: vitest: not found");
      expect(result.findings![0]!.body).toContain("sh: vitest: not found");
    });

    it("never accepts a deleted or renamed test file, even with a green test command", async () => {
      seedTests();
      const before = git(repo, "rev-parse", "HEAD");
      const run = withTestCommand(["sh", "-c", "exit 0"], fakeSandbox(output(), (r) => {
        agent(r.worktree, "rm", "-q", "test/cart.test.js");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("fail");
      expect(git(seen!.worktree, "rev-parse", "HEAD")).toBe(before);
    });

    it("passes a commit that adds a new test and changes source", async () => {
      seedTests();
      const run = runners(fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "new.test.js"), "n\n");
        writeFileSync(join(r.worktree, "a.txt"), "changed\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("pass");
    });

    it("does not apply to a read-only pack", async () => {
      seedTests();
      const sandbox = fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "new\n");
        commitIn(r.worktree);
      });
      const result = await runAgent(deps(sandbox), context("test_design"), "test_design");
      expect(result.outcome).toBe("pass");
    });

    it("applies to verifying too: touching a locked test fails", async () => {
      seedTests();
      const d = deps(fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "changed\n");
        commitIn(r.worktree);
      }));
      const result = await runAgent(d, context("verifying"), "verifying");
      expect(result.outcome).toBe("fail");
      expect(result.detail?.lockedFiles).toEqual(["test/cart.test.js"]);
      // Verifying's own fault: the run failed (it runs again), and Build is sent no finding to fix.
      expect(result.detail?.runFailed).toBe(true);
      expect(result.findings ?? []).toEqual([]);
    });

    it("verifying can add a new test and commit cleanly", async () => {
      seedTests();
      const d = deps(fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "new.test.js"), "n\n");
        commitIn(r.worktree);
      }));
      const result = await runAgent(d, context("verifying"), "verifying");
      expect(result.outcome).toBe("pass");
    });
  });

  it("fails a run the sandbox stopped as stuck, with the detector's reason", async () => {
    const run = runners(async (r) => {
      setSeen(r);
      mkdirSync(join(r.runDir, "out"), { recursive: true });
      return { exitCode: 137, timedOut: false, aborted: false, stuck: "the same call 4 times in a row: Bash npm test", transcriptPath: "t" };
    });
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ error: "stuck: the same call 4 times in a row: Bash npm test" });
  });

  it("hands the sandbox a line watcher that reads the transcript as it streams", async () => {
    const run = runners(fakeSandbox(output()));
    await run.implementing!(context("implementing"));
    expect(typeof seen!.onLine).toBe("function");
    expect(seen!.onLine!("→ Bash npm test")).toBeNull();
  });

  it("records the commit a writable pass ended on, and mounts a per-task session dir", async () => {
    const run = runners(fakeSandbox(output(), (r) => {
      writeFileSync(join(r.worktree, "a.txt"), "changed\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice");
    }));
    const ctx = context("implementing");
    const result = await run.implementing!(ctx);
    expect(result.outcome).toBe("pass");
    expect(result.run?.outputCommit).toBe(git(seen!.worktree, "rev-parse", "HEAD"));
    expect(result.run?.outputCommit).not.toBe(result.run?.inputCommit);
    expect(seen!.sessionMount).toBe(join(stateDir, "tasks", ctx.task.id, "session"));
    expect(existsSync(seen!.sessionMount!)).toBe(true);
  });

  it("gives the verifier no session folder of the card's, and no slice_list tool", async () => {
    await runAgent(deps(fakeSandbox(output())), context("verifying"), "verifying");
    expect(seen!.sessionMount).toBeUndefined();
  });

  it("runs the verifier on another family than the implementer's when that credential is there, and says so on the run", async () => {
    const started = vi.fn(async () => {});
    await runAgent(deps(fakeSandbox(output())), { ...context("verifying"), started }, "verifying");
    expect(started).toHaveBeenCalledWith(expect.objectContaining({ engine: "codex:sol" }));
  });

  it("caps the run's time at the minutes Build's budget has left, when that is smaller than its own limit", async () => {
    const run = runners(fakeSandbox(output()));
    await run.implementing!({ ...context("implementing"), budgetMinutes: 7 });
    expect((seen!.input as { limits: { timeoutMs: number } }).limits.timeoutMs).toBe(7 * 60_000);
    expect(seen!.timeoutMs).toBe(7 * 60_000);
    await run.implementing!({ ...context("implementing"), budgetMinutes: 1000 });
    expect((seen!.input as { limits: { timeoutMs: number } }).limits.timeoutMs).toBe(30 * 60_000);
  });

  it("gives the sandbox the time budget the stage input carries, not the pack's flat default", async () => {
    const run = runners(fakeSandbox(output()));
    const slice = { title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] };
    const planned = {
      ...context("implementing"),
      approvals: [
        { id: "ap1", kind: "awaiting_approval", decision: "approved", requested: { brief: "b", criteria: [], assumptions: [], slices: [slice, slice, slice] } } as unknown as StageContext["approvals"][number],
      ],
    };
    await run.implementing!(planned);
    const input = seen!.input as { limits: { timeoutMs: number } };
    expect(input.limits.timeoutMs).toBe(3 * 30 * 60_000);
    expect(seen!.timeoutMs).toBe(input.limits.timeoutMs);
  });

  it("fails a verifying pass that left uncommitted changes, resetting the worktree, same as implementing", async () => {
    const d = deps(fakeSandbox(output(), (r) => writeFileSync(join(r.worktree, "junk.txt"), "x")));
    const result = await runAgent(d, context("verifying"), "verifying");
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ error: "verifying left uncommitted changes: ?? junk.txt", runFailed: true });
    expect(result.findings ?? []).toEqual([]);
    expect(existsSync(join(seen!.worktree, "junk.txt"))).toBe(false);
  });

  it("fails a pass that left uncommitted changes, and resets the worktree", async () => {
    const run = runners(
      fakeSandbox(output(), (r) => writeFileSync(join(r.worktree, "junk.txt"), "x")),
    );
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ error: "implementer left uncommitted changes: ?? junk.txt", uncommitted: ["?? junk.txt"] });
    // The next round learns which files were lost: the reset removed them from the disk.
    expect(result.findings).toEqual([expect.objectContaining({ title: "uncommitted changes left", body: expect.stringContaining("?? junk.txt") })]);
    expect(existsSync(join(seen!.worktree, "junk.txt"))).toBe(false);
  });

  it("resets a dirty worktree after a failed run", async () => {
    const run = runners(
      fakeSandbox(output({ ok: false, outcome: "fail", error: "boom" }), (r) =>
        writeFileSync(join(r.worktree, "junk.txt"), "x"),
      ),
    );
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("fail");
    expect(existsSync(join(seen!.worktree, "junk.txt"))).toBe(false);
  });

  it("fails with the transcript hint when the container left no result", async () => {
    const run = runners(async (r) => {
      setSeen(r);
      return { exitCode: 137, timedOut: false, aborted: false, transcriptPath: "t" };
    });
    const result = await run.triage!(context("triage"));
    expect(result.outcome).toBe("fail");
    expect(String(result.detail?.error)).toContain("exit code 137");
  });

  it("falls back to the summary and ticket criteria when triage has no answer", async () => {
    const run = runners(fakeSandbox(output()));
    const result = await run.triage!(context("triage"));
    expect(result.detail).toMatchObject({ brief: "did it", criteria: ["works"], outcome: "plan" });
  });

  it("prefers answer.questions on triage needs_input", async () => {
    const questions = [{ question: "q?", recommended: "r" }];
    const run = runners(
      fakeSandbox(output({ outcome: "needs_input", needsInput: [], answer: { kind: "questions", questions } })),
    );
    const result = await run.triage!(context("triage"));
    expect(result.detail).toEqual({ summary: "did it", questions, answer: { kind: "questions", questions } });
  });
});
