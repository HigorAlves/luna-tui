// The allow-roots: every path a tool names, symlinks followed, must lie in the run's roots. The
// reviewer's probes (a glob over the Codex home, /proc's environ files, a symlink in the worktree
// to the login, a write back through a glob) are cases here, against a real filesystem.
import { mkdirSync, mkdtempSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { type GuardContext, checkCall } from "../guards.ts";

const base = mkdtempSync(join(tmpdir(), "roots-"));
const work = join(base, "work");
const out = join(base, "out");
const scratch = join(base, "luna-scratch");
const codex = join(base, ".codex");
const plugin = join(base, "plugin");
for (const dir of [work, out, scratch, codex, plugin, join(work, "src"), join(work, ".codex"), join(scratch, ".agents", "skills", "tdd")]) mkdirSync(dir, { recursive: true });
writeFileSync(join(codex, "auth.json"), '{"tokens":{}}');
writeFileSync(join(work, "src", "a.ts"), "export {};\n");
writeFileSync(join(work, ".codex", "config.toml"), "model = 'x'\n");
writeFileSync(join(scratch, ".agents", "skills", "tdd", "SKILL.md"), "# tdd\n");
symlinkSync(join(codex, "auth.json"), join(work, "link-to-codex"));
symlinkSync(codex, join(work, "codex-dir"));

const READ_ONLY: GuardContext = {
  writable: false,
  branch: "task/x",
  workRoot: work,
  outRoot: out,
  roots: { scratch, read: [plugin] },
  commands: ["cat", "ls", "head", "echo", "git log", "git diff", "git -C", "gh issue view", "curl", "pnpm", "sh"],
};
const WRITABLE: GuardContext = { ...READ_ONLY, writable: true };

const exec = (command: string, policy = READ_ONLY) => checkCall({ tool: "exec", input: { command } }, policy);
const bash = (command: string, policy = READ_ONLY) => checkCall({ tool: "bash", input: { command } }, policy);
const read = (path: string, extra: Record<string, unknown> = {}, policy = READ_ONLY) => checkCall({ tool: "read", input: { path, ...extra } }, policy);
const write = (path: string, policy = READ_ONLY) => checkCall({ tool: "write", input: { path } }, policy);
const refused = { allow: false, reason: expect.stringMatching(/outside this stage's roots/) };

describe("allow-roots", () => {
  describe("a path outside the roots is refused, whatever names it", () => {
    it.each([
      join(codex, "auth.json"),
      `${base}/./.codex/auth.json`,
      `${base}//.codex/auth.json`,
      `${work}/../.codex/auth.json`,
      "/proc/1/environ",
      "/proc/self/environ",
      "/sys/kernel",
      "/etc/passwd",
      "/dev/tcp/127.0.0.1/80",
      join(tmpdir(), "other-run", "x"),
      "link-to-codex",
      `${work}/link-to-codex`,
      "codex-dir/auth.json",
      "~/.codex/auth.json",
    ])("read %s", (path) => {
      expect(read(path)).toEqual(refused);
    });

    it("refuses a search whose folder or absolute pattern leaves the roots", () => {
      expect(read(codex, { pattern: "*" })).toEqual(refused);
      expect(read(".", { pattern: "/proc/*/environ" })).toEqual(refused);
      expect(read(".", { pattern: "../../**/auth.json" })).toEqual(refused);
    });

    it.each([
      `cat ${codex}/auth.json`,
      "cat /proc/1/environ",
      "head /proc/self/environ",
      "cat link-to-codex",
      "cat codex-dir/auth.json",
      `git -C ${codex} log`,
      `git diff --no-index ${codex}/auth.json src/a.ts`,
      `curl file://${codex}/auth.json`,
    ])("exec %j", (command) => {
      expect(exec(command)).toEqual(refused);
    });

    it.each([
      [`echo '{}' > ${base}/.cod*/auth.json`, WRITABLE],
      ["cat /proc/1/environ", READ_ONLY],
      [`cat ${base}/.code?/auth.json`, READ_ONLY],
      [`cat ${base}/.[c]odex/auth.json`, READ_ONLY],
      ["cat link-to-codex", READ_ONLY],
      ["pnpm test > /etc/x", WRITABLE],
      ["cat /dev/tcp/1.2.3.4/80", READ_ONLY],
      [`sh -c 'cat ${codex}/auth.json'`, READ_ONLY],
      ["echo hi > src/a.ts", READ_ONLY],
      ["echo hi >> src/.git/config", WRITABLE],
    ] as const)("bash %j", (command, policy) => {
      expect(bash(command, policy)).toMatchObject({ allow: false });
    });

    it("refuses a git --output outside the roots in a writable stage too", () => {
      expect(exec(`git log --output=${base}/x`, { ...WRITABLE })).toEqual(refused);
    });

    it.each([join(codex, "auth.json"), join(tmpdir(), "elsewhere.txt"), `${work}/link-to-codex`, `${work}/codex-dir/config.toml`])("write %s", (path) => {
      expect(write(path, WRITABLE)).toMatchObject({ allow: false });
    });
  });

  describe("everything inside them works", () => {
    it.each([join(work, "src", "a.ts"), "src/a.ts", join(out, "notes.md"), join(scratch, "x.json"), join(plugin, "skills", "tdd", "SKILL.md"), "$HOME/.agents/skills/tdd/SKILL.md", `${work}/.codex/config.toml`, ".codex/config.toml"])("read %s", (path) => {
      expect(read(path)).toEqual({ allow: true });
    });

    it.each(["cat src/a.ts", "cat .codex/config.toml", "ls", "ls .", "git log --oneline -5 -- src/a.ts", "git diff origin/main...HEAD", "gh issue view 12 --repo o/r", "cat /dev/null", "curl -s https://example.com/x"])("exec %j", (command) => {
      expect(exec(command)).toEqual({ allow: true });
    });

    it.each(["pnpm test 2>/dev/null", "pnpm test 2>&1", "pnpm test > out.log", `echo hi > ${out}/x.txt`, "cat src/a.ts | head -5", `curl -s -o ${scratch}/x.tgz https://example.com/x.tgz`])("bash %j", (command) => {
      expect(bash(command, WRITABLE)).toEqual({ allow: true });
    });

    it("writes the worktree in a writable stage, /out and the scratch folder in any", () => {
      expect(write("src/b.ts", WRITABLE)).toEqual({ allow: true });
      expect(write(join(work, ".codex", "config.toml"), WRITABLE)).toEqual({ allow: true });
      expect(write(join(out, "files", "x.md"))).toEqual({ allow: true });
      expect(write(join(scratch, "new", "x.md"))).toEqual({ allow: true });
      expect(write("src/b.ts")).toEqual({ allow: false, reason: expect.stringMatching(/read-only stage/) });
    });

    it("names the scratch folder when it refuses a write to /tmp", () => {
      expect(write(join(tmpdir(), "x.txt"), WRITABLE)).toEqual({ allow: false, reason: expect.stringContaining(scratch) });
    });
  });

  describe("a shell command (Claude's Bash) expands nothing", () => {
    it.each(["echo $(id)", "echo `id`", "cat <(env)", "diff <(ls) >(cat)", "cat /proc/$PPID/environ", "echo ${GH_TOKEN}", "echo $GH_TOKEN", 'echo "$HOME"', "echo $'\\x2f'"])("refuses %j", (command) => {
      expect(bash(command, WRITABLE)).toEqual({ allow: false, reason: expect.stringMatching(/expan|substitution/) });
    });

    it("lets a literal $ through in single quotes, and a credential the stage names", () => {
      expect(bash("echo 'costs $5' '$(id)'", WRITABLE)).toEqual({ allow: true });
      expect(bash('echo "$QA_PASSWORD"', { ...WRITABLE, expandable: ["QA_PASSWORD"] })).toEqual({ allow: true });
      expect(bash('echo "${QA_PASSWORD}"', { ...WRITABLE, expandable: ["QA_PASSWORD"] })).toEqual({ allow: true });
      expect(bash("echo $GH_TOKEN", { ...WRITABLE, expandable: ["QA_PASSWORD"] })).toMatchObject({ allow: false });
    });
  });

  it("leaves paths alone without roots (a host run, the rule tests)", () => {
    const { roots: _r, ...open } = READ_ONLY;
    expect(read("/etc/passwd", {}, open)).toEqual({ allow: true });
    expect(exec("cat /proc/1/environ", open)).toEqual({ allow: true });
  });
});

describe("a symlink whose target does not exist yet", () => {
  // realpath fails on a dangling link; resolving its parent instead would keep the link's own
  // name under /work and let a write through it create a file anywhere.
  const gone = join(base, "nowhere");
  symlinkSync(join(gone, "auth.json"), join(work, "dangling-file"));
  symlinkSync(gone, join(work, "dangling-dir"));
  symlinkSync(join(work, "loop-b"), join(work, "loop-a"));
  symlinkSync(join(work, "loop-a"), join(work, "loop-b"));
  symlinkSync("src/new.ts", join(work, "relative-inside"));

  it("is followed to where it points, even though nothing is there", () => {
    expect(read(join(work, "dangling-file"))).toMatchObject(refused);
    const outside = { allow: false, reason: expect.stringMatching(/outside/) };
    expect(write(join(work, "dangling-file"), WRITABLE)).toMatchObject(outside);
    expect(write(join(work, "dangling-dir", "auth.json"), WRITABLE)).toMatchObject(outside);
    expect(exec(`cat ${join(work, "dangling-file")}`)).toMatchObject(refused);
    // A bare name is a path when an entry by that name is there, link or not.
    expect(checkCall({ tool: "exec", input: { command: "cat dangling-file", cwd: work } }, READ_ONLY)).toMatchObject(refused);
  });

  it("refuses a loop of links instead of hanging", () => {
    expect(read(join(work, "loop-a")).allow).toBe(false);
  });

  it("still allows a dangling link whose target is inside the roots", () => {
    expect(write(join(work, "relative-inside"), WRITABLE)).toEqual({ allow: true });
  });
});

describe("arguments that only look like absolute paths", () => {
  it("lets git log -L and git diff -I through: a line range or a regex is not a path", () => {
    expect(exec("git log -L28,63:docs/configuration.md --oneline")).toEqual({ allow: true });
    expect(exec('git diff -I"^[|] (GET|POST) [|] .(/packs|/runs)" HEAD')).toEqual({ allow: true });
  });

  it("still reads a path glued to a short option or after a range's colon", () => {
    expect(exec("git diff -I/etc/passwd")).toMatchObject(refused);
    expect(exec("ls -la/etc")).toMatchObject(refused);
    expect(exec("git log -L1,2:/etc/passwd")).toMatchObject(refused);
  });
});

describe("a root with wildcard segments", () => {
  const session = join(base, "session");
  const results = join(session, "projects", "-work", "abc123", "tool-results");
  mkdirSync(results, { recursive: true });
  writeFileSync(join(results, "b1.txt"), "big output\n");
  writeFileSync(join(session, ".claude.json"), "{}\n");
  writeFileSync(join(session, "projects", "-work", "abc123", "transcript.jsonl"), "{}\n");
  const policy: GuardContext = { ...READ_ONLY, roots: { scratch, read: [`${session}/projects/*/*/tool-results`] } };

  it("reads the run's saved tool results, and nothing else of the session folder", () => {
    expect(read(join(results, "b1.txt"), {}, policy)).toEqual({ allow: true });
    expect(read(join(session, ".claude.json"), {}, policy)).toMatchObject(refused);
    expect(read(join(session, "projects", "-work", "abc123", "transcript.jsonl"), {}, policy)).toMatchObject(refused);
    expect(read(join(results, "..", "..", "..", "..", ".claude.json"), {}, policy)).toMatchObject(refused);
    expect(read(join(session, "projects", "-work", "tool-results", "b1.txt"), {}, policy)).toMatchObject(refused);
    expect(exec(`cat ${join(results, "b1.txt")}`, policy)).toEqual({ allow: true });
  });

  it("never writes there", () => {
    expect(write(join(results, "b1.txt"), { ...policy, writable: true })).toMatchObject({ allow: false });
  });
});

describe("the code graph root", () => {
  it("is readable in the Claude and the eve policies, and writable in neither", async () => {
    const { guardPolicy: claudePolicy } = await import("../../../runtimes/claude/run.ts");
    const { guardPolicy: evePolicy } = await import("../../../runtimes/eve/run.ts");
    const { PACKS } = await import("@hardness/contracts");
    const paths = { work, out, scratch, input: join(base, "in"), factoryRoot: base };
    const input = { task: { branch: "task/x", source: null }, context: {} } as never;
    for (const policy of [claudePolicy({ pack: PACKS.triage, input, paths } as never), evePolicy(PACKS.triage, { input, paths } as never)]) {
      expect(policy.roots?.read).toContain("/graph");
      expect(read("/graph/graphify-out/graph.json", {}, { ...policy, workRoot: work }).allow).toBe(true);
      expect(write("/graph/graphify-out/graph.json", { ...policy, workRoot: work })).toMatchObject({ allow: false });
    }
  });
});
