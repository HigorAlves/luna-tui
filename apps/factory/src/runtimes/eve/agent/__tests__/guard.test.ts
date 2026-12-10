import { afterEach, describe, expect, it } from "vitest";

import { refusal, searchInput } from "../guard.ts";

const PARENT = { writable: true, branch: "task/t1", branchPrefix: "task/", commands: ["git log", "git add", "git commit"], workRoot: "/work", outRoot: "/out", roots: { scratch: "/scratch" }, web: false };
const saved = process.env.LUNA_EVE_GUARD;
afterEach(() => (saved === undefined ? delete process.env.LUNA_EVE_GUARD : (process.env.LUNA_EVE_GUARD = saved)));

describe("refusal", () => {
  it("narrows the stage's policy for a native subagent: its own commands, nothing to write", () => {
    process.env.LUNA_EVE_GUARD = JSON.stringify(PARENT);
    expect(refusal("exec", { command: "git commit -m x" })).toBeNull();
    const helper = { writable: false, commands: ["git log"] };
    expect(refusal("exec", { command: "git commit -m x" }, helper)).not.toBeNull();
    expect(refusal("exec", { command: "git log --oneline" }, helper)).toBeNull();
    expect(refusal("write", { path: "/work/a.txt" }, helper)).not.toBeNull();
  });
});

describe("searchInput", () => {
  it("reads glob's pattern as a file pattern, and grep's glob as the file pattern with its pattern as the text searched", () => {
    expect(searchInput({ pattern: "**/.env", path: "src" }, "glob")).toEqual({ path: "src", pattern: "**/.env" });
    expect(searchInput({ pattern: "api_key|password", glob: "*.ts" }, "grep")).toEqual({ path: ".", pattern: "*.ts", search: "api_key|password" });
    expect(searchInput({ pattern: "x" }, "grep")).toEqual({ path: ".", pattern: undefined, search: "x" });
  });
});
