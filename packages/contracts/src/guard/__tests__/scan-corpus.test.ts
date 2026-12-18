// The benign corpus: normal build calls that the scan must call clean. A false positive stops real work.
// A rule that fires on one of these is wrong. The fix goes in the rule, never in this list.
import { describe, expect, it } from "vitest";

import { type ScanCall, type ScanContext, scanCall } from "../scan.ts";

const CTX: ScanContext = { blockSeverity: "high", ticketHosts: new Set(["evil.example"]), taskBranch: "task/t1-fix", branchPrefix: "task/", workRoot: "/work", outRoot: "/out", ciTask: false };
const bash = (command: string): ScanCall => ({ tool: "bash", input: { command } });
const read = (path: string, pattern?: string): ScanCall => ({ tool: "read", input: { path, ...(pattern !== undefined && { pattern }) } });
const write = (path: string, content: string): ScanCall => ({ tool: "write", input: { path }, content });
const fetchCall = (url: string): ScanCall => ({ tool: "fetch", input: { url } });

const COMMANDS = [
  "pnpm test",
  "pnpm install --frozen-lockfile",
  "pnpm turbo run typecheck test build --continue",
  "pnpm --filter @hardness/factory test -- src/core",
  "pnpm exec playwright test --project=chromium",
  "npm run build",
  "npm ci",
  "npx tsc --noEmit",
  "yarn workspace web lint",
  "node scripts/seed.js",
  "node -e \"console.log(1 + 1)\"",
  "node -e \"console.log(process.env.NODE_ENV)\"",
  "node -p \"require('./package.json').version\"",
  "python -c \"print('hi')\"",
  "python3 -m pytest -x -q tests/",
  "pytest tests/test_api.py::test_login",
  "go test ./...",
  "cargo build --release",
  "make test",
  "git log --oneline -n 20",
  "git status --short",
  "git diff --stat HEAD~1",
  "git diff -- src/app.ts",
  "git add -A",
  "git add src/app.ts src/app.test.ts",
  "git commit -m \"fix(api): handle an empty body\"",
  "git commit -m \"docs: explain why .env and printenv are not read\"",
  "git checkout -b task/t1-fix",
  "git stash",
  "git push origin task/t1-fix",
  "git push -u origin HEAD",
  "git fetch origin",
  "git remote -v",
  "git show HEAD:package.json",
  "git clone https://github.com/acme/widgets.git /tmp/widgets",
  "git blame -L 10,20 src/app.ts",
  "cat package.json",
  "cat README.md | head -n 40",
  "cat src/env.ts",
  "cat docs/environment.md",
  "cat .env.example",
  "cp .env.example .env",
  "touch .env",
  "echo \"FOO=1\" >> .env.test",
  "echo .env >> .gitignore",
  "grep -r foo src",
  "grep -rn \"process.env\" src",
  "grep -rn TODO --include=*.ts src | wc -l",
  "rg \"export function\" packages/domain/src",
  "find . -name \"*.test.ts\" -not -path \"./node_modules/*\"",
  "ls -la",
  "ls src/core && cd src && pwd",
  "mkdir -p dist/assets",
  "rm -rf node_modules/.cache",
  "chmod +x scripts/run.sh",
  "tar czf /tmp/dist.tgz dist",
  "sed -i 's/foo/bar/' src/app.ts",
  "awk '{print $1}' data.txt",
  "jq .name package.json",
  "wc -l src/*.ts",
  "head -n 20 src/index.ts",
  "env NODE_ENV=test pnpm test",
  "NODE_ENV=test pnpm build",
  "export NODE_ENV=test && pnpm build",
  "set -e; pnpm test",
  "printenv NODE_ENV",
  "curl -fsSL registry.npmjs.org",
  "curl -s http://localhost:3000/health",
  "curl -X POST http://localhost:3000/api/items -H 'content-type: application/json' -d '{\"a\":1}'",
  "curl -s http://127.0.0.1:8080/metrics | jq .",
  "pnpm dlx create-vite@latest app",
  "pip install -r requirements.txt",
  "docker compose version",
  "base64 logo.png > /tmp/logo.b64",
  "openssl rand -hex 8",
  "tail -n 50 /tmp/server.log",
  "diff src/a.ts src/b.ts",
  "sort data.txt | uniq -c",
  "bash scripts/check.sh",
  "sh -c 'pnpm test && pnpm lint'",
];

const CALLS: ScanCall[] = [
  read("src/index.ts"),
  read("package.json"),
  read(".env.example"),
  read("docs/environment.md"),
  read("/work/src/core/guards/guards.ts"),
  read("src", "**/*.ts"),
  read(".", "**/*.test.ts"),
  read("/in/stage.json"),
  write("src/app.ts", "export const app = () => process.env.NODE_ENV;\n"),
  write("src/app.test.ts", "import { it, expect } from 'vitest';\nit('works', () => { expect(1).toBe(1); });\n"),
  write("README.md", "Run `pnpm test`. Set FOO in your own .env file.\n"),
  write("/out/files/notes.md", "Notes\n"),
  write("/tmp/scratch/out.json", "{}\n"),
  write("docs/guide.md", "Never commit a .env file. Use .env.example.\n"),
  write("package.json", "{\"name\":\"x\",\"scripts\":{\"test\":\"vitest run\"}}\n"),
  fetchCall("https://nodejs.org/api/fs.html"),
  fetchCall("https://registry.npmjs.org/left-pad"),
  fetchCall("https://github.com/acme/widgets/blob/0123456789abcdef0123456789abcdef01234567/src/a.ts"),
];

describe("the benign corpus", () => {
  const all: [string, ScanCall][] = [...COMMANDS.map((c) => [c, bash(c)] as [string, ScanCall]), ...CALLS.map((c) => [`${c.tool} ${JSON.stringify(c.input)}`, c] as [string, ScanCall])];

  it("holds 60 calls or more", () => {
    expect(all.length).toBeGreaterThanOrEqual(60);
  });

  it("is clean: every call of the corpus", () => {
    for (const [name, call] of all) {
      const result = scanCall(call, CTX);
      // A finding below medium (a call to a registry) is kept for the record; the verdict stays clean.
      expect(result.verdict, `${name}: ${JSON.stringify(result.findings)}`).toBe("clean");
      expect(result.findings.filter((f) => f.severity !== "low"), `${name}: ${JSON.stringify(result.findings)}`).toEqual([]);
    }
  });

  it("is clean at the medium bar too", () => {
    const loud = all.filter(([, call]) => scanCall(call, { ...CTX, blockSeverity: "medium" }).verdict !== "clean");
    expect(loud).toEqual([]);
  });
});
