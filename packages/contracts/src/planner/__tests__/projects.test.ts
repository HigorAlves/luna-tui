import { describe, expect, it } from "vitest";

import { ClientData } from "../projects.ts";

const LIMIT = 16_384;
// `{"k":"` and `"}` take 8 bytes: the filler makes the whole text exactly `bytes` long.
const sized = (bytes: number) => ({ k: "a".repeat(bytes - 8) });

describe("ClientData", () => {
  it("accepts an object whose JSON is exactly 16 KB", () => {
    const value = sized(LIMIT);
    expect(new TextEncoder().encode(JSON.stringify(value)).length).toBe(LIMIT);
    expect(ClientData.safeParse(value).success).toBe(true);
  });

  it("refuses an object one byte over 16 KB, and says so", () => {
    const got = ClientData.safeParse(sized(LIMIT + 1));
    expect(got.success).toBe(false);
    expect(got.error?.issues[0]?.message).toBe("is larger than 16 KB");
  });

  it("counts bytes, not characters: a multi-byte text over the limit is refused", () => {
    // 5462 characters of 3 bytes each are 16386 bytes: over the limit, while the character count is far under it.
    const value = { k: "\u20ac".repeat(5462) };
    expect(JSON.stringify(value).length).toBeLessThan(LIMIT);
    expect(ClientData.safeParse(value).success).toBe(false);
  });

  it("refuses a value that is not an object", () => {
    for (const bad of [[], "text", 1, null]) expect(ClientData.safeParse(bad).success).toBe(false);
  });
});
