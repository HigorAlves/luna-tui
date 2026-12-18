import { describe, expect, it } from "vitest";

import { engineInfo } from "../engines.ts";

const free = { available: true };

describe("engineInfo auth", () => {
  it("is the subscription for a Claude engine that names no auth", () => {
    expect(engineInfo("claude:haiku", free).auth).toBe("subscription");
  });

  it("is the API key for a Jev engine that names no auth", () => {
    expect(engineInfo("jev", free).auth).toBe("api-key");
  });

  it("is the engine's own auth when it names one", () => {
    expect(engineInfo("codex:luna", free).auth).toBe("chatgpt");
    expect(engineInfo("openai:luna", free).auth).toBe("api-key");
  });
});

describe("engineInfo availability", () => {
  it("carries the reason only when the engine is not available", () => {
    expect(engineInfo("claude:haiku", { available: false, reason: "no token" }).reason).toBe("no token");
    expect("reason" in engineInfo("claude:haiku", { available: true, reason: "ignored" })).toBe(false);
  });
});
