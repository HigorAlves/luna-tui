import { describe, expect, it } from "vitest";

import { refsIn } from "../slack-refs.ts";

describe("refsIn", () => {
  it("writes a pull request URL as owner/repo#number", () => {
    expect(refsIn("review https://github.com/o/a/pull/212 please")).toEqual([{ kind: "pr", ref: "o/a#212" }]);
  });

  it("writes a GitHub issue URL as an issue", () => {
    expect(refsIn("see https://github.com/o/a/issues/9.")).toEqual([{ kind: "issue", ref: "o/a#9" }]);
  });

  it("finds Jira keys and skips look-alikes", () => {
    expect(refsIn("PLAT-123 blocks ABC2-7, not UTF-8 or SHA-256")).toEqual([
      { kind: "jira", ref: "PLAT-123" },
      { kind: "jira", ref: "ABC2-7" },
    ]);
  });

  it("keeps other URLs as written, without Slack markup or trailing punctuation", () => {
    expect(refsIn("<https://example.com/doc?a=1|the doc> and https://example.org/x).")).toEqual([
      { kind: "url", ref: "https://example.com/doc?a=1" },
      { kind: "url", ref: "https://example.org/x" },
    ]);
  });

  it("lists each ref once", () => {
    expect(refsIn("https://github.com/o/a/pull/1 https://github.com/o/a/pull/1 PLAT-1 PLAT-1")).toEqual([
      { kind: "pr", ref: "o/a#1" },
      { kind: "jira", ref: "PLAT-1" },
    ]);
  });

  it("does not read a Jira key inside a URL", () => {
    expect(refsIn("https://acme.atlassian.net/browse/PLAT-5")).toEqual([{ kind: "url", ref: "https://acme.atlassian.net/browse/PLAT-5" }]);
  });

  it("returns nothing for plain text", () => {
    expect(refsIn("lunch at noon?")).toEqual([]);
  });
});
