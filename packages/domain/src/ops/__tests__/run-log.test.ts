// What becomes of a container's output before anybody reads it: whole lines, whatever pieces they came in,
// their time apart from their text, and no secret whole or across a piece's edge.
import { describe, expect, it } from "vitest";

import { LINE_CAP, LineSplitter, logRedactor, parseStamped, shown } from "../run-log.ts";

const T = "2026-12-01T10:00:00.123456789Z";
const secret = ["sk", "live", "q".repeat(24)].join("_");

describe("LineSplitter", () => {
  const feed = (chunks: Buffer[]) => {
    const splitter = new LineSplitter();
    const lines = chunks.flatMap((c) => splitter.push(c));
    return { lines, rest: splitter.rest() };
  };
  it("makes the same lines however the bytes are cut, a character split across two chunks included", () => {
    const text = Buffer.from(`um\nção ${secret} é\n\nlast`);
    const whole = feed([text]);
    expect(whole).toEqual({ lines: ["um", `ção ${secret} é`, ""], rest: "last" });
    for (let size = 1; size < text.length; size++) {
      const chunks = Array.from({ length: Math.ceil(text.length / size) }, (_, i) => text.subarray(i * size, (i + 1) * size));
      expect(feed(chunks)).toEqual(whole);
    }
  });
  it("drops a carriage return, and holds no more of one line than its cap", () => {
    expect(feed([Buffer.from("a\r\nb\r\n")]).lines).toEqual(["a", "b"]);
    const splitter = new LineSplitter(20_000);
    for (let i = 0; i < 50; i++) splitter.push(Buffer.alloc(1000, "x"));
    const [line] = splitter.push(Buffer.from("tail\nnext\n"));
    expect(line!.length).toBeGreaterThan(1000);
    expect(line!.length).toBeLessThanOrEqual(20_000);
    expect(splitter.push(Buffer.from("after\n"))).toEqual(["after"]);
  });
});

describe("parseStamped", () => {
  it("takes docker's time off a line, and is null for a line docker did not stamp (its own error)", () => {
    expect(parseStamped(`${T} hello`)).toEqual({ at: T, text: "hello" });
    expect(parseStamped(`${T} `)).toEqual({ at: T, text: "" });
    expect(parseStamped("Error response from daemon: No such container: x")).toBeNull();
  });
  it("joins a long line docker stamped again at each 16 KB, so a secret across the edge is one text", () => {
    const head = "x".repeat(16384 - 10);
    const text = `${head}${secret}`;
    const raw = `${T} ${text.slice(0, 16384)}${T.replace("123", "124")} ${text.slice(16384)}`;
    expect(parseStamped(raw)).toEqual({ at: T, text });
    expect(logRedactor([{ KEY: secret }])(parseStamped(raw)!.text)).toBe(`${head}[secret:KEY]`);
  });
  it("leaves a time the program itself printed in a short line alone", () => {
    expect(parseStamped(`${T} at ${T} it ran`)).toEqual({ at: T, text: `at ${T} it ran` });
  });
});

describe("logRedactor", () => {
  it("replaces the machine's and the repository's values, their encoded forms, and token shapes nobody named", () => {
    const redact = logRedactor([{ JIRA: "machine-token-1" }, { DB: "repo/pass word" }]);
    expect(redact("a machine-token-1 b repo/pass word c")).toBe("a [secret:JIRA] b [secret:DB] c");
    expect(redact(Buffer.from("machine-token-1").toString("base64"))).toBe("[secret:JIRA]");
    expect(redact(encodeURIComponent("repo/pass word"))).toBe("[secret:DB]");
    expect(redact(`token ${["ghp", "a".repeat(36)].join("_")}`)).not.toContain("ghp_a");
  });
  it("replaces each line of a value of several lines: a log is read line by line", () => {
    const pem = ["-----BEGIN KEY-----", "MIIBVgIBADANBgkqhkiG9w0BAQEFAASC", "abc", "-----END KEY-----"].join("\n");
    const redact = logRedactor([{ PEM: pem }]);
    expect(redact("MIIBVgIBADANBgkqhkiG9w0BAQEFAASC")).toBe("[secret:PEM]");
    // A piece too short to be a secret is not hunted for.
    expect(redact("abc")).toBe("abc");
  });
  it("takes values by the same name from two places, and an empty one", () => {
    const redact = logRedactor([{ KEY: "first-value" }, { KEY: "second-value" }, { KEY: "" }]);
    expect(redact("first-value second-value")).toBe("[secret:KEY] [secret:KEY]");
  });
});

describe("shown", () => {
  it("redacts before it cuts, so no half of a secret is left at the cut", () => {
    const redact = logRedactor([{ KEY: secret }]);
    const text = shown(`${"x".repeat(LINE_CAP - 5)}${secret}${"y".repeat(50)}`, redact);
    expect(text).not.toContain(secret.slice(0, 5));
    expect(text.endsWith("(line cut)")).toBe(true);
  });
  it("drops the tail of a line that was already cut when it was read, where half a secret may be", () => {
    const redact = logRedactor([{ KEY: secret }]);
    const splitter = new LineSplitter(20_000);
    const [line] = splitter.push(Buffer.from(`${"x".repeat(19_990)}${secret}\n`));
    expect(line!.length).toBeGreaterThan(1000);
    expect(line).not.toContain("sk_live");
    expect(shown(line!, redact)).not.toContain("sk_");
  });
});
