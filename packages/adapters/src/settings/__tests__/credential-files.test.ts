import { chmodSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { beforeEach, describe, expect, it } from "vitest";

import { givenCredential } from "@hardness/testing/credentials";
import { credentialFiles } from "../credential-files.ts";

const TOKEN = "ghp_0123456789abcdefghij";
let dir: string;
const credential = (id: string, token = TOKEN) => ({ ...givenCredential("github", { token }), id, source: "store" as const });
const mode = (path: string) => lstatSync(path).mode & 0o777;

beforeEach(() => {
  dir = join(mkdtempSync(join(tmpdir(), "credentials-")), "store");
});

describe("credentialFiles", () => {
  it("keeps each one in a file of 0600 in a folder of 0700, and reads it back", () => {
    const store = credentialFiles(dir);
    store.save(credential("c1"));
    store.bury("env-github");
    expect(mode(dir)).toBe(0o700);
    expect(readdirSync(dir).sort()).toEqual(["c1.github.json", "env-github.deleted"]);
    expect(mode(join(dir, "c1.github.json"))).toBe(0o600);
    expect(mode(join(dir, "env-github.deleted"))).toBe(0o600);
    expect(credentialFiles(dir).load()).toEqual({ credentials: [credential("c1")], tombstones: ["env-github"] });
    store.remove("c1");
    store.unbury("env-github");
    expect(credentialFiles(dir).load()).toEqual({ credentials: [], tombstones: [] });
  });

  it("is empty where there is no folder", () => {
    expect(credentialFiles(dir).load()).toEqual({ credentials: [], tombstones: [] });
  });

  it("replaces a file by a rename: an open file still reads the old one, whole", () => {
    const store = credentialFiles(dir);
    store.save(credential("c1"));
    const before = lstatSync(join(dir, "c1.github.json")).ino;
    store.save(credential("c1", "ghp_another0123456789abcd"));
    expect(lstatSync(join(dir, "c1.github.json")).ino).not.toBe(before);
    expect(mode(join(dir, "c1.github.json"))).toBe(0o600);
    expect(readdirSync(dir)).toEqual(["c1.github.json"]);
  });

  it("leaves the old file and nothing half-written when a write fails", () => {
    const store = credentialFiles(dir);
    store.save(credential("c1"));
    const before = readFileSync(join(dir, "c1.github.json"), "utf8");
    // A folder where the file would go: the rename fails.
    mkdirSync(join(dir, "c2.github.json"));
    expect(() => store.save(credential("c2"))).toThrow();
    expect(readdirSync(dir).sort()).toEqual(["c1.github.json", "c2.github.json"]);
    expect(readFileSync(join(dir, "c1.github.json"), "utf8")).toBe(before);
  });

  it("removes what a stop left half-written, and closes a file someone opened up", () => {
    credentialFiles(dir).save(credential("c1"));
    writeFileSync(join(dir, `c1.github.json.${"0".repeat(12)}.tmp`), "{");
    chmodSync(join(dir, "c1.github.json"), 0o644);
    expect(credentialFiles(dir).load().credentials).toHaveLength(1);
    expect(readdirSync(dir)).toEqual(["c1.github.json"]);
    expect(mode(join(dir, "c1.github.json"))).toBe(0o600);
  });

  it("sweeps only its own half-written files: a file of another name, a folder and a link stay", () => {
    mkdirSync(join(dir, `c2.github.json.${"a".repeat(12)}.tmp`), { recursive: true });
    writeFileSync(join(dir, "notes.tmp"), "mine");
    writeFileSync(join(dir, "c1.github.json.short.tmp"), "mine");
    symlinkSync(join(dir, "notes.tmp"), join(dir, `c3.github.json.${"b".repeat(12)}.tmp`));
    credentialFiles(dir).load();
    expect(readdirSync(dir).sort()).toEqual(["c1.github.json.short.tmp", `c2.github.json.${"a".repeat(12)}.tmp`, `c3.github.json.${"b".repeat(12)}.tmp`, "notes.tmp"]);
  });

  it("counts a file that cannot be read as that credential with no secret, and says only its name", () => {
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "broken.github.json"), `{"secrets":{"token":"${TOKEN}"`);
    writeFileSync(join(dir, "other.github.json"), JSON.stringify(credential("c9")));
    writeFileSync(join(dir, "kind.jira.json"), JSON.stringify(credential("kind")));
    const said: string[] = [];
    const { credentials } = credentialFiles(dir, (line) => said.push(line)).load();
    expect(credentials.map((c) => [c.id, c.kind, c.source, c.secrets])).toEqual([["broken", "github", "store", {}], ["kind", "jira", "store", {}], ["other", "github", "store", {}]]);
    expect(said).toHaveLength(3);
    expect(said.join()).not.toContain(TOKEN);
  });

  it("takes a link for no credential, and no file of another name", () => {
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "outside"), JSON.stringify(credential("link")));
    symlinkSync(join(dir, "outside"), join(dir, "link.github.json"));
    writeFileSync(join(dir, "c1.gitlab.json"), "{}");
    expect(credentialFiles(dir).load()).toEqual({ credentials: [], tombstones: [] });
  });

  it("refuses to open a folder that is there and cannot be read: an empty store would bring the environment back", () => {
    credentialFiles(dir).bury("env-github");
    chmodSync(dir, 0o000);
    try {
      expect(() => credentialFiles(dir).load()).toThrow(/credential store .* cannot be read \(EACCES\)/);
    } finally {
      chmodSync(dir, 0o700);
    }
    const file = join(dir, "a-file");
    writeFileSync(file, "x");
    expect(() => credentialFiles(file).load()).toThrow(/ENOTDIR/);
  });

  it("is closed to others whatever the umask is", () => {
    const umask = process.umask(0o000);
    try {
      credentialFiles(dir).save(credential("c1"));
    } finally {
      process.umask(umask);
    }
    expect([mode(dir), mode(join(dir, "c1.github.json"))]).toEqual([0o700, 0o600]);
  });

  it("takes no id that is a path", () => {
    const store = credentialFiles(dir);
    for (const id of ["../c1", "a/b", "", ".", "C1", "a.b"]) expect(() => store.save(credential(id)), id).toThrow();
  });
});
