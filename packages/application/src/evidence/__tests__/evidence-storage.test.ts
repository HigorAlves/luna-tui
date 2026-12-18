import { describe, expect, it } from "vitest";

import { localEvidenceStorage } from "@hardness/testing/adapters/evidence-storage";
import { evidenceRetentionDays } from "../evidence-store.ts";
import { localStorage } from "../evidence-storage.ts";

describe("the local storage", () => {
  it("uploads nothing and has nothing, in the port's fallback and as an adapter", async () => {
    for (const storage of [localStorage(), localEvidenceStorage()]) {
      expect(await storage.put({ slug: "o/a", name: "n", path: "/x", contentType: "image/png" })).toBeNull();
      expect(await storage.has("o/a", "https://x.example/a")).toBe(false);
    }
  });
});

describe("evidenceRetentionDays", () => {
  it("is the repository's evidence.retention_days, else 180, and never the machine's", () => {
    expect(evidenceRetentionDays(null)).toBe(180);
    expect(evidenceRetentionDays({ factory: { evidence: { retention_days: 30 } } } as never)).toBe(30);
    expect(evidenceRetentionDays({ factory: { evidence: { retention_days: 0 } } } as never)).toBe(0);
  });
});
