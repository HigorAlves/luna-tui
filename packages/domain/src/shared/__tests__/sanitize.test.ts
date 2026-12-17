import { describe, expect, it } from "vitest";

import { redact } from "../sanitize/redact.ts";
import { safe } from "../sanitize/safe.ts";

describe("redacting secret-shaped tokens", () => {
  // Built at run time: a literal of this shape blocks the push.
  const tokens = [
    ["sk-ant-", "api03-" + "A1b2C3d4E5f6G7h8"],
    ["gh", "p_" + "a".repeat(24)],
    ["github_pat_", "11ABCDEFG0" + "x".repeat(20)],
    ["xox", "b-" + "1234567890-abcdefghij"],
    ["AKIA", "ABCDEFGHIJKLMNOP"],
    ["eyJ", "hbGciOiJIUzI1NiJ9AAAAAA" + "." + "payloadpayload1234" + "." + "signature12345"],
  ].map(([a, b]) => `${a}${b}`);

  it("turns each token shape into [redacted], in safe() too, and leaves ordinary text alone", () => {
    for (const token of tokens) {
      expect(redact(`my key is ${token} ok`)).toBe("my key is [redacted] ok");
      expect(safe(`the key: ${token}`)).toBe("the key: [redacted]");
    }
    expect(redact("a sk-short and ghp_short and plain AKIA text")).toBe("a sk-short and ghp_short and plain AKIA text");
  });
});

describe("a foreign text never draws a link or an image", () => {
  it("breaks an inline link, an image and a reference definition, and keeps the address readable", () => {
    expect(safe("see [the docs](https://evil.example/login)")).toBe("see [the docs] (https\u200b://evil.example/login)");
    expect(safe("![p](https://evil.example/p.png?d=1)")).toBe("![p] (https\u200b://evil.example/p.png?d=1)");
    // A definition on its own line would turn a later `[a]` or `![a]` into a link or a fetched image.
    expect(safe("[a]: https://evil.example/x")).toBe("[a] : https\u200b://evil.example/x");
  });

  it("breaks a bare address GitHub would link, and the URL forms of a closing keyword, the way it breaks #123", () => {
    const broken = (text: string) => safe(text);
    for (const [text, kept] of [
      ["go to https://evil.example/login now", "https\u200b://evil.example/login"],
      ["go to http://evil.example now", "http\u200b://evil.example"],
      ["go to HTTPS://EVIL.example now", "HTTPS\u200b://EVIL.example"],
      ["go to www.evil.example now", "www\u200b.evil.example"],
      ["Closes https://github.com/acme/app/issues/12", "https\u200b://github.com/acme/app/issues/12"],
      ["fixes https://github.com/acme/app/pull/3", "https\u200b://github.com/acme/app/pull/3"],
    ] as const) {
      expect(broken(text), text).toContain(kept);
      expect(broken(text), text).not.toMatch(/https?:\/\/|www\./i);
    }
    expect(broken("Fixes GH-12")).not.toContain("GH-12");
  });
});
