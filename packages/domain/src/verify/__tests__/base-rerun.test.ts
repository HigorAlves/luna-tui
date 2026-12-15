import { describe, expect, it } from "vitest";

import { failingTestFiles, failingTurboTasks, narrowedArgv, narrowedTurboTasks } from "../base-rerun.ts";

describe("failingTestFiles", () => {
  it("names each test file of a FAIL line once, stripping colour and a project label", () => {
    const text = [
      " \u001b[41m\u001b[1m FAIL \u001b[22m\u001b[49m src/a.test.ts > one > two",
      " FAIL  |unit| src/b.spec.tsx > case",
      " FAIL  src/a.test.ts > another case",
      "AssertionError: nope",
    ].join("\n");
    expect(failingTestFiles(text)).toEqual(["src/a.test.ts", "src/b.spec.tsx"]);
  });

  it("names a file with its turbo package, so one package's src/app.test.ts is never another's (DISC-53: nine lambdas have one, and the file lambda's fails on develop in the sandbox)", () => {
    const out = ["@discover/lambdas-evaluation:test:unit:  FAIL  src/app.test.ts > evaluation lambda OpenAPI document > S3", "@discover/lambdas-file:test:unit:  FAIL  src/app.test.ts > uploads"].join("\n");
    expect(failingTestFiles(out)).toEqual(["@discover/lambdas-evaluation:src/app.test.ts", "@discover/lambdas-file:src/app.test.ts"]);
    expect(failingTestFiles("@discover/lambdas-file:test:unit:  FAIL  src/app.test.ts > uploads")).not.toContain("@discover/lambdas-evaluation:src/app.test.ts");
    // Files of two packages cannot be one narrowed command: the whole check runs.
    expect(narrowedArgv(["sh", "-c", "yarn turbo run test:unit"], failingTestFiles(out))).toBeNull();
  });

  it("narrows a turbo check to its one package and the failing files, through turbo so dependencies build, keeping the environment it set (DISC-53: a whole-suite base run took an hour)", () => {
    const turbo = "NODE_OPTIONS=--max-old-space-size=4096 yarn turbo run test:unit --output-logs=errors-only --continue --concurrency=3 --filter='./apps/api...'";
    expect(narrowedArgv(["sh", "-c", turbo], ["@discover/api:src/modules/forms/__test__/forms.componentSignedUrls.test.ts"])).toEqual([
      "sh",
      "-c",
      "NODE_OPTIONS=--max-old-space-size=4096 yarn turbo run test:unit --output-logs=errors-only --filter='@discover/api' -- 'src/modules/forms/__test__/forms.componentSignedUrls.test.ts'",
    ]);
    // Through turbo still, so the packages the task depends on are built first (a fresh clone has no dist/: DISC-53's narrowed run never started).
    expect(narrowedArgv(["sh", "-c", "pnpm turbo run test --filter=web"], ["web:src/a.test.ts"])).toEqual(["sh", "-c", "pnpm turbo run test --output-logs=errors-only --filter='web' -- 'src/a.test.ts'"]);
    // A file with no package beside a turbo command, or a runner turbo is not run through, is not narrowed.
    expect(narrowedArgv(["sh", "-c", turbo], ["src/a.test.ts"])).toBeNull();
    // npx runs the repository's own turbo (node_modules/.bin), as yarn and pnpm do: Discover's checks are `npx turbo run …`.
    expect(narrowedArgv(["sh", "-c", "npx turbo run test"], ["web:src/a.test.ts"])).toEqual(["sh", "-c", "npx turbo run test --output-logs=errors-only --filter='web' -- 'src/a.test.ts'"]);
    expect(narrowedArgv(["sh", "-c", "bunx turbo run test"], ["web:src/a.test.ts"])).toBeNull();
  });

  it("is empty when the output names no test file, and when too many files failed to name them (an environment fault fails them all)", () => {
    expect(failingTestFiles("error TS2304: Cannot find name 'x'")).toEqual([]);
    const many = Array.from({ length: 40 }, (_, n) => `FAIL src/f${n}.test.ts > x`).join("\n");
    expect(failingTestFiles(many)).toEqual([]);
  });
});

describe("narrowedArgv", () => {
  it("appends the files to a package manager's test script, quoted, inside the sh -c line a luna.yaml check runs as", () => {
    expect(narrowedArgv(["sh", "-c", "pnpm run test"], ["src/a.test.ts"])).toEqual(["sh", "-c", "pnpm run test 'src/a.test.ts'"]);
    expect(narrowedArgv(["sh", "-c", "cd 'machine' && pnpm --filter x test"], ["a b.test.ts", "c.test.ts"])).toEqual(["sh", "-c", "cd 'machine' && pnpm --filter x test 'a b.test.ts' 'c.test.ts'"]);
  });

  it("appends the files to a detected command, and puts npm's after --", () => {
    expect(narrowedArgv(["pnpm", "run", "test"], ["a.test.ts"])).toEqual(["pnpm", "run", "test", "a.test.ts"]);
    expect(narrowedArgv(["npm", "test"], ["a.test.ts"])).toEqual(["npm", "test", "--", "a.test.ts"]);
    expect(narrowedArgv(["sh", "-c", "npm run test"], ["a.test.ts"])).toEqual(["sh", "-c", "npm run test -- 'a.test.ts'"]);
  });

  it("gives up (null, so the whole check runs) for a line it cannot narrow safely, and for a quote in a file name", () => {
    expect(narrowedArgv(["sh", "-c", "pnpm run build && pnpm run test"], ["a.test.ts"])).toBeNull();
    expect(narrowedArgv(["sh", "-c", "pnpm run test | tee out"], ["a.test.ts"])).toBeNull();
    expect(narrowedArgv(["sh", "-c", "cargo test"], ["a.test.ts"])).toBeNull();
    expect(narrowedArgv(["pnpm", "run", "test"], [])).toBeNull();
    expect(narrowedArgv(["pnpm", "run", "test"], ["it's.test.ts"])).toBeNull();
    expect(narrowedArgv(["pnpm", "run", "test"], ["--config=evil.test.ts"])).toBeNull();
  });
});

describe("failingTurboTasks", () => {
  it("names each failed turbo task once, from turbo's summary, colour stripped, a comma list too", () => {
    const text = "\u001b[31m Tasks:    72 successful, 73 total\u001b[39m\nFailed:    @discover/ui#test:unit\n ERROR  run failed: command  exited (1)";
    expect(failingTurboTasks(text)).toEqual(["@discover/ui#test:unit"]);
    expect(failingTurboTasks("Failed:    web#test, @a/b#test\nFailed:    web#test")).toEqual(["web#test", "@a/b#test"]);
  });

  it("is empty when turbo named no failed task, and when too many failed to name them", () => {
    expect(failingTurboTasks("Test Files  73 passed (73)")).toEqual([]);
    const many = `Failed:    ${Array.from({ length: 40 }, (_, n) => `p${n}#test`).join(", ")}`;
    expect(failingTurboTasks(many)).toEqual([]);
  });
});

describe("narrowedTurboTasks", () => {
  it("narrows a turbo check to the packages whose task failed, keeping the environment it set (a jsdom teardown error failed @discover/ui with every file passing)", () => {
    expect(narrowedTurboTasks(["sh", "-c", "npx turbo run test:unit --concurrency=4"], ["@discover/ui#test:unit"])).toEqual([
      "sh",
      "-c",
      "npx turbo run test:unit --output-logs=errors-only --filter='@discover/ui'",
    ]);
    expect(narrowedTurboTasks(["sh", "-c", "CI=1 pnpm turbo run test"], ["web#test", "@a/b#test"])).toEqual(["sh", "-c", "CI=1 pnpm turbo run test --output-logs=errors-only --filter='web' --filter='@a/b'"]);
  });

  it("gives up (null, so nothing is narrowed) for another task than the check's, a line that is not turbo's, an unsafe name, or no task", () => {
    expect(narrowedTurboTasks(["sh", "-c", "npx turbo run test:unit"], ["@discover/ui#build"])).toBeNull();
    expect(narrowedTurboTasks(["sh", "-c", "yarn test"], ["web#test"])).toBeNull();
    expect(narrowedTurboTasks(["sh", "-c", "npx turbo run test"], ["we'b#test"])).toBeNull();
    expect(narrowedTurboTasks(["sh", "-c", "npx turbo run test"], [])).toBeNull();
  });
});
