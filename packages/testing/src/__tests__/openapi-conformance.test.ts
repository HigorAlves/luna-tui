import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, describe, expect, it } from "vitest";

// Runs the real setup file in a child vitest: only a whole run shows that a file with a broken answer fails.
const dir = mkdtempSync(join(tmpdir(), "conformance-"));
afterAll(() => rmSync(dir, { recursive: true, force: true }));

function run(fixture: string, env: Record<string, string> = {}) {
  const here = import.meta.dirname;
  const result = spawnSync("pnpm", ["exec", "vitest", "run", "--config", join(here, "fixtures/vitest.config.ts"), "--root", join(here, "../.."), "--reporter=default"], {
    cwd: join(here, "../.."),
    env: { ...process.env, CONFORMANCE_FIXTURE: fixture, OPENAPI_CONFORMANCE_REPORT: "", ...env },
    encoding: "utf8",
  });
  return { status: result.status, output: `${result.stdout}${result.stderr}` };
}

// Each test starts a child vitest, which takes seconds on a loaded machine.
describe("the OpenAPI check of every test file (openapi-conformance.ts)", { timeout: 60_000 }, () => {
  it("fails a file that answers with a body that breaks the document", () => {
    const { status, output } = run("breaking");
    expect(status).not.toBe(0);
    expect(output).toContain("answers that break the OpenAPI document");
    expect(output).toContain("GET /probe");
  });

  it("writes the violation to OPENAPI_CONFORMANCE_REPORT and passes the file when the variable is set", () => {
    const report = join(dir, "report.jsonl");
    const { status, output } = run("breaking", { OPENAPI_CONFORMANCE_REPORT: report });
    expect(status, output).toBe(0);
    const lines = readFileSync(report, "utf8").trim().split("\n").map((line) => JSON.parse(line));
    expect(lines).toHaveLength(1);
    expect(lines[0]).toMatchObject({ route: "GET /probe", status: 200, file: expect.stringContaining("breaking.fixture.ts") });
  });

  it("passes a file that never loads the HTTP layer, and does not load it", () => {
    const { status, output } = run("quiet");
    expect(status, output).toBe(0);
  });
});
