import { chmodSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { beforeEach, describe, expect, it } from "vitest";

import { givenCredential } from "../../test/credentials.ts";
import { credentialFiles } from "./credential-files.ts";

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
    expect(readdirSync(dir).sort()).toEqual(["c1.json", "env-github.deleted"]);
    expect(mode(join(dir, "c1.json"))).toBe(0o600);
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
    const before = lstatSync(join(dir, "c1.json")).ino;
    store.save(credential("c1", "ghp_another0123456789abcd"));
    expect(lstatSync(join(dir, "c1.json")).ino).not.toBe(before);
    expect(mode(join(dir, "c1.json"))).toBe(0o600);
    expect(readdirSync(dir)).toEqual(["c1.json"]);
  });

  it("leaves the old file and nothing half-written when a write fails", () => {
    const store = credentialFiles(dir);
    store.save(credential("c1"));
    const before = readFileSync(join(dir, "c1.json"), "utf8");
    // A folder where the file would go: the rename fails.
    mkdirSync(join(dir, "c2.json"));
    expect(() => store.save(credential("c2"))).toThrow();
    expect(readdirSync(dir).sort()).toEqual(["c1.json", "c2.json"]);
    expect(readFileSync(join(dir, "c1.json"), "utf8")).toBe(before);
  });

  it("removes what a stop left half-written, and closes a file someone opened up", () => {
    credentialFiles(dir).save(credential("c1"));
    writeFileSync(join(dir, "c1.json.abc.tmp"), "{");
    chmodSync(join(dir, "c1.json"), 0o644);
    expect(credentialFiles(dir).load().credentials).toHaveLength(1);
    expect(readdirSync(dir)).toEqual(["c1.json"]);
    expect(mode(join(dir, "c1.json"))).toBe(0o600);
  });

  it("skips what is no credential and says only its name", () => {
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "broken.json"), `{"secrets":{"token":"${TOKEN}"`);
    writeFileSync(join(dir, "other.json"), JSON.stringify(credential("c9")));
    writeFileSync(join(dir, "outside"), JSON.stringify(credential("link")));
    symlinkSync(join(dir, "outside"), join(dir, "link.json"));
    const said: string[] = [];
    expect(credentialFiles(dir, (line) => said.push(line)).load().credentials).toEqual([]);
    expect(said).toEqual(["credentials: broken.json is not a credential and was skipped", "credentials: other.json is not a credential and was skipped"]);
  });

  it("takes no id that is a path", () => {
    const store = credentialFiles(dir);
    for (const id of ["../c1", "a/b", "", ".", "C1", "a.b"]) expect(() => store.save(credential(id)), id).toThrow();
  });
});
