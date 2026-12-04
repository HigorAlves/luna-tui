import { describe, expect, it, vi } from "vitest";

import { type Learned, tagged } from "@application/agents/decision-truth.ts";
import { judgePrivacy, privacyTexts } from "../frame-privacy.ts";

const answer = (choice: string, confidence: number) => ({ exposure: { choice, confidence } });

describe("privacyTexts", () => {
  it("flattens, drops the empty and the repeated, and splits a text over 1000 characters; nothing is left out", () => {
    const texts = privacyTexts([{ text: "a\n\nb  c" }, { text: "a b c" }, { text: "   " }, { text: "x".repeat(1500) }, ...Array.from({ length: 60 }, (_, i) => ({ text: `t${i}` }))]);
    expect(texts[0]).toBe("a b c");
    expect(texts[1]).toHaveLength(1000);
    expect(texts[2]).toHaveLength(500);
    expect(texts).toHaveLength(63);
    expect(new Set(texts).size).toBe(63);
  });
});

describe("judgePrivacy", () => {
  const ask = (reply: unknown) => vi.fn(async () => reply as Record<string, unknown>);
  it("is clear only for none at proceed", async () => {
    expect(await judgePrivacy(ask(answer("none", 0.9)), {}, ["x"], null)).toBe("clear");
    expect(await judgePrivacy(ask(answer("none", 0.6)), {}, ["x"], null)).toBe("exposed");
    expect(await judgePrivacy(ask(answer("credential", 0.9)), {}, ["x"], null)).toBe("exposed");
    expect(await judgePrivacy(ask(answer("personal_data", 0.55)), {}, ["x"], null)).toBe("exposed");
  });
  it("is not judged with no decision or an error, and asks nothing for no text", async () => {
    expect(await judgePrivacy(null, {}, ["x"], null)).toBe("not_judged");
    expect(await judgePrivacy(vi.fn(async () => { throw new Error("down"); }), {}, ["x"], null)).toBe("not_judged");
    const never = ask(answer("none", 0.9));
    expect(await judgePrivacy(never, {}, [], null)).toBe("clear");
    expect(never).not.toHaveBeenCalled();
  });
  it("asks in batches of 40 and is exposed when any batch is not none", async () => {
    const texts = Array.from({ length: 85 }, (_, i) => `t${i}`);
    const decide = vi.fn(async (_p: string, c: { frames: { texts: string[] } }) => (c.frames.texts.includes("t50") ? answer("credential", 0.9) : answer("none", 0.9)) as Record<string, unknown>);
    expect(await judgePrivacy(decide as never, {}, texts, null)).toBe("exposed");
    expect(decide).toHaveBeenCalledTimes(2);
    const clear = ask(answer("none", 0.9));
    expect(await judgePrivacy(clear, {}, texts, null)).toBe("clear");
    expect(clear).toHaveBeenCalledTimes(3);
  });
  it("asks frame_privacy with a frames check context", async () => {
    const decide = ask(answer("none", 0.9));
    await judgePrivacy(decide, {}, ["Cart"], "/repo");
    expect(decide).toHaveBeenCalledWith("frame_privacy", { kind: "frames", frames: { texts: ["Cart"] } }, "/repo");
  });
});

describe("judgePrivacy teaches frame_privacy", () => {
  // A token-shaped string built at runtime: GitHub's push protection reads source files.
  const token = ["gh", "p_"].join("") + "d".repeat(36);
  const sink = () => {
    const learned: Learned[] = [];
    return { learned, truth: { learned: async (fact: Learned) => (learned.push(fact), true) } };
  };
  const decide = (choice: string) => async () => tagged({ answer: answer(choice, 0.9), recordId: "rec-frames" });

  it("says credential when the secrets redactor matches the text read off the frames, even if the decision said none", async () => {
    const { learned, truth } = sink();
    await judgePrivacy(decide("none"), {}, [`the key ${token}`], null, { truth, taskId: "task-1" });
    expect(learned).toEqual([{ pack: "frame_privacy", recordId: "rec-frames", label: { exposure: { choice: "credential" } }, kind: "fact", source: "frame_redactor", taskId: "task-1" }]);
  });

  it("labels nothing when the redactor does not match: not matching does not prove none", async () => {
    const { learned, truth } = sink();
    await judgePrivacy(decide("none"), {}, ["Sign in", "Welcome back"], null, { truth, taskId: "task-1" });
    expect(learned).toEqual([]);
  });

  it("labels nothing when no decision ran, and never throws when the sink does", async () => {
    const { learned, truth } = sink();
    await judgePrivacy(null, {}, [`the key ${token}`], null, { truth, taskId: "t" });
    expect(learned).toEqual([]);
    await expect(judgePrivacy(decide("none"), {}, [`the key ${token}`], null, { truth: { learned: async () => Promise.reject(new Error("disk")) }, taskId: "t" })).resolves.toBe("clear");
  });
});
