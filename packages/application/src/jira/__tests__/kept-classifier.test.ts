import { describe, expect, it } from "vitest";
import type { IssueContext, TaskClassification } from "@hardness/contracts";

import type { IssueClassifier } from "@application/agents/classify.ts";
import { keptClassifier } from "../kept-classifier.ts";

const reading: TaskClassification = { kind: "task", ready: true, size: 2, confidence: 0.9, at: "2026-01-01T00:00:00.000Z", model: "m" };
const issue: IssueContext = { title: "Rename the setting", description: "Rename it in the form.", labels: [], source: "jira:X-1" };

const memory = () => {
  const map = new Map<string, unknown>();
  return { map, get: async (k: string) => map.get(k), set: async (k: string, v: unknown) => void map.set(k, v) };
};
const counting = (answers: Array<TaskClassification | null>) => {
  const seen: IssueContext[] = [];
  const classifier: IssueClassifier = { classify: async (i) => (seen.push(i), answers[seen.length - 1] ?? null) };
  return { seen, classifier };
};

describe("the classification of an issue is kept by what the pack reads", () => {
  it("asks once for the same issue, also from a new classifier on the same keep (a restart)", async () => {
    const keep = memory();
    const a = counting([reading]);
    await keptClassifier(a.classifier, keep).classify(issue);
    const b = counting([]);
    expect(await keptClassifier(b.classifier, keep).classify(issue)).toEqual(reading);
    expect(b.seen).toHaveLength(0);
  });

  it("asks again when the issue changes", async () => {
    const keep = memory();
    const a = counting([reading, reading]);
    const kept = keptClassifier(a.classifier, keep);
    await kept.classify(issue);
    await kept.classify({ ...issue, description: "Rename it in the form and the API." });
    expect(a.seen).toHaveLength(2);
  });

  it("never keeps a call that gave nothing", async () => {
    const keep = memory();
    const a = counting([null, reading]);
    const kept = keptClassifier(a.classifier, keep);
    expect(await kept.classify(issue)).toBeNull();
    expect(keep.map.size).toBe(0);
    expect(await kept.classify(issue)).toEqual(reading);
    expect(a.seen).toHaveLength(2);
  });
});
