import { existsSync, readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { describe, expect, it } from "vitest";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..", "..", "..");
const githubDir = resolve(root, ".github");
const readmePath = resolve(githubDir, "README.md");
const read = (): string => (existsSync(readmePath) ? readFileSync(readmePath, "utf8") : "");

describe(".github/README.md install guide", () => {
  // @scenario:S1
  it("S1 @scenario:S1 root README.md is absent and .github/README.md exists", () => {
    expect(existsSync(resolve(root, "README.md"))).toBe(false);
    expect(existsSync(readmePath)).toBe(true);
  });

  // @scenario:S2
  it("S2 @scenario:S2 every relative link and the logo src resolves from .github/", () => {
    const text = read();
    expect(text).not.toBe("");
    const targets = [...text.matchAll(/\]\(([^)\s]+)\)/g), ...text.matchAll(/src="([^"]+)"/g)]
      .map((m) => m[1] as string)
      .filter((t) => !/^([a-z][a-z0-9+.-]*:|#|\/\/)/i.test(t))
      .map((t) => t.split("#")[0] as string)
      .filter((t) => t !== "");
    expect(targets).toContain("../apps/site/public/icon.png");
    const missing = targets.filter((t) => !existsSync(resolve(githubDir, t)));
    expect(missing).toEqual([]);
  });
});
