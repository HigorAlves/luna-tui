import { describe, expect, it } from "vitest";

import { alsoOnBase, confirmOnBase } from "../sweep-baseline.ts";

const pkg = "@acme/svc";
const fail = (file: string, name: string) => `${pkg}:test:unit:  FAIL  ${file} > ${name}`;
const totals = (n: number, files: number) => [`${pkg}:test:unit:  Test Files  ${files} failed | 17 passed (18)`, `${pkg}:test:unit:       Tests  ${n} failed | 667 passed (669)`];
const run = (tests: Array<[string, string]>, files = 1) => [...tests.map(([f, n]) => fail(f, n)), ...totals(tests.length, files), `${pkg}#test:unit:  ERROR command (/work/svc) yarn run test:unit exited (1)`].join("\n");

const keys = ["src/keys.test.ts", "round-trips through a signer"] as const;
const boot = ["src/boot.test.ts", "boots with a bucket"] as const;

describe("alsoOnBase by failing test", () => {
  it("takes the card's failures as the base's when the base fails the same tests and more, whatever the totals say", () => {
    expect(alsoOnBase(run([[...keys]]), run([[...keys], [...boot]], 2))).toBe(true);
  });

  it("keeps a test only the card fails as the card's, even when every line of its output is the base's", () => {
    expect(alsoOnBase(run([[...keys], [...boot]], 2), run([[...keys]]))).toBe(false);
  });

  it("keeps the text compare for a runner it does not read", () => {
    expect(alsoOnBase("not ok 1 - widget\nFAILED: widget", "not ok 1 - widget\nFAILED: widget")).toBe(true);
    expect(alsoOnBase("not ok 2 - gadget\nFAILED: gadget", "not ok 1 - widget\nFAILED: widget")).toBe(false);
  });

  it("keeps the text compare when the totals report more failures than the output names", () => {
    const card = [fail(...keys), ...totals(3, 1)].join("\n");
    expect(alsoOnBase(card, run([[...keys]]))).toBe(false);
  });

  it("keeps a package failure that names no test as the card's", () => {
    const card = `${run([[...keys]])}\n@acme/other#test:unit:  ERROR command (/work/other) yarn run test:unit exited (1)`;
    expect(alsoOnBase(card, run([[...keys]]))).toBe(false);
  });
});

describe("confirmOnBase: quarantine", () => {
  const checks = [{ name: "unit", run: "yarn test" }];
  const deps = (base: string, extra: Partial<Parameters<typeof confirmOnBase>[1]> = {}) => ({
    checks,
    base: async () => "d".repeat(40),
    clone: async () => ({ path: "/c" }),
    remove: async () => {},
    run: async () => ({ reports: [{ name: "unit", ok: false, tail: base }] }),
    ...extra,
  });

  it("passes a check whose failing tests all fail on the base, and lists them once with the check", async () => {
    const result = await confirmOnBase({ status: "failed", ran: ["unit"], failed: [{ name: "unit", tail: "" }], outputs: { unit: run([[...keys]]) } }, deps(run([[...keys], [...boot]], 2)));
    expect(result).toMatchObject({ status: "passed", failed: [], redOnBase: ["unit"], quarantined: [{ check: "unit", tests: [`${pkg}:${keys[0]} > ${keys[1]}`] }] });
    expect(result.note).toContain("quarantined in unit");
  });

  it("asks the base again alone for a test its first answer does not name, before the card owns it", async () => {
    const asked: string[][] = [];
    const cut = `${pkg}#test:unit:  ERROR command (/work/svc) yarn run test:unit exited (1)`;
    const result = await confirmOnBase(
      { status: "failed", ran: ["unit"], failed: [{ name: "unit", tail: "" }], outputs: { unit: run([[...keys]]) } },
      deps(cut, {
        checks: [{ name: "unit", run: "yarn turbo run test:unit --filter=./apps/*" }],
        run: async (commands) => (asked.push(commands.map((c) => c.argv.join(" "))), { reports: commands.map((c) => ({ name: c.name, ok: false, tail: asked.length === 1 ? cut : run([[...keys]]) })) }),
      }),
    );
    expect(asked).toHaveLength(2);
    expect(asked[1]![0]).toContain("src/keys.test.ts");
    expect(result.status).toBe("passed");
  });

  it("hands the implementer only the tests the card fails alone", async () => {
    const result = await confirmOnBase({ status: "failed", ran: ["unit"], failed: [{ name: "unit", tail: "" }], outputs: { unit: run([[...keys], [...boot]], 2) } }, deps(run([[...keys]])));
    expect(result.status).toBe("failed");
    expect(result.failed[0]!.own).toEqual([`${pkg}:${boot[0]} > ${boot[1]}`]);
    expect(result.quarantined).toEqual([{ check: "unit", tests: [`${pkg}:${keys[0]} > ${keys[1]}`] }]);
  });

  it("says in the note that the repository's image lacks a tool the base run could not find", async () => {
    const base = ["sh: 1: widgetc: not found", fail(...keys), ...totals(1, 1)].join("\n");
    const result = await confirmOnBase({ status: "failed", ran: ["unit"], failed: [{ name: "unit", tail: "" }], outputs: { unit: run([[...keys]]) } }, deps(base));
    expect(result.note).toMatch(/`widgetc` is missing in the repository's image.*sandbox\.image\.base/);
  });
});
