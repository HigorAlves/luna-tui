import { describe, expect, it } from "vitest";

import { WRITING_MEMORY_FLOOR_GB, writingSizeOf } from "../writing-size.ts";

const full = { cpu: 4, memoryGb: 12 };
const none = { cpu: null, memory_gb: null };

describe("the writing size", () => {
  it("is absent when the repository sets nothing: the sandbox's size throughout", () => {
    expect(writingSizeOf(full, none)).toBeNull();
  });

  it("takes each field the repository sets and the sandbox's own for the other", () => {
    expect(writingSizeOf(full, { cpu: 1, memory_gb: 3 })).toEqual({ cpu: 1, memoryGb: 3 });
    expect(writingSizeOf(full, { cpu: 2, memory_gb: null })).toEqual({ cpu: 2, memoryGb: 12 });
    expect(writingSizeOf(full, { cpu: null, memory_gb: 4 })).toEqual({ cpu: 4, memoryGb: 4 });
  });

  it("is never more than the sandbox's size", () => {
    expect(writingSizeOf(full, { cpu: 16, memory_gb: 64 })).toBeNull();
    expect(writingSizeOf(full, { cpu: 16, memory_gb: 6 })).toEqual({ cpu: 4, memoryGb: 6 });
  });

  it("raises a memory below the floor to it, so the container is never killed for being small", () => {
    expect(writingSizeOf(full, { cpu: 1, memory_gb: 1 })).toEqual({ cpu: 1, memoryGb: WRITING_MEMORY_FLOOR_GB });
  });

  it("keeps the floor under a sandbox that is itself smaller", () => {
    expect(writingSizeOf({ cpu: 4, memoryGb: 1 }, { cpu: 1, memory_gb: 1 })).toEqual({ cpu: 1, memoryGb: 1 });
  });

  it("is absent when it would be the sandbox's size anyway", () => {
    expect(writingSizeOf(full, { cpu: 4, memory_gb: 12 })).toBeNull();
  });
});
