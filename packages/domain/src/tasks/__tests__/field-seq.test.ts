// `If-Match` is per field: only a field the edit names, changed after the number it was made on, is stale.
import { describe, expect, it } from "vitest";

import { StaleSeqError, requireFresh, staleField } from "../field-seq.ts";

describe("staleField", () => {
  const row = { fieldSeq: { title: 10, due_at: 12, archiveReason: 7 } };
  it("is the first named field that changed after the number, by its column's name", () => {
    expect(staleField(row, ["description", "title"], 9)).toBe("title");
    expect(staleField(row, ["dueAt"], 11)).toBe("dueAt");
    expect(staleField(row, ["archiveReason"], 6)).toBe("archiveReason");
  });
  it("is none when the fields named did not change since, or never changed, or the edit was made on that very number", () => {
    expect(staleField(row, ["description"], 1)).toBeNull();
    expect(staleField(row, ["title"], 10)).toBeNull();
    expect(staleField(row, [], 1)).toBeNull();
    expect(staleField({}, ["title"], 1)).toBeNull();
  });
  it("never reads an inherited name as a field", () => {
    expect(staleField(row, ["constructor", "toString"], 0)).toBeNull();
  });
});

describe("requireFresh", () => {
  it("throws naming the field, and does nothing with no number", () => {
    expect(() => requireFresh({ fieldSeq: { title: 10 } }, ["title"], 9)).toThrow(StaleSeqError);
    expect(() => requireFresh({ fieldSeq: { title: 10 } }, ["title"], 9)).toThrow(/^title changed after 9$/);
    requireFresh({ fieldSeq: { title: 10 } }, ["title"], null);
  });
});
