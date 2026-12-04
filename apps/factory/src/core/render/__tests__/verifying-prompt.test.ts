import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const prompt = readFileSync(new URL("../../../../prompts/verifying.md", import.meta.url), "utf8");

describe("the verifying prompt on a criterion that names a whole-repository command", () => {
  it("tells the reviewer not to run it, to mark the result as proved by the machine's checks and to name the check", () => {
    expect(prompt).toMatch(/Do not run that command/);
    expect(prompt).toContain(`proved by the machine's checks`);
    expect(prompt).toContain(`proved_by: "machine_checks"`);
    expect(prompt).toMatch(/`check` set to the name of that check exactly as Repo checks lists it/);
  });

  it("says the checks run after the review, not before it, and that a helper is asked for once", () => {
    expect(prompt).not.toMatch(/already run these and they passed/);
    expect(prompt).toMatch(/runs these after your review/);
    expect(prompt).toMatch(/one request.*do not ask again/s);
  });

  it("names no build tool: the repository's own prepare step builds what a test needs", () => {
    expect(prompt).not.toMatch(/turbo/i);
  });
});
