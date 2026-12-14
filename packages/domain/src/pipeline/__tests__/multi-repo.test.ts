import { describe, expect, it } from "vitest";

import { childRepoOf, umbrellaState, validateChildRepos } from "../multi-repo.ts";

const child = (repo?: string) => ({ title: "t", goal: "g", acceptance_criteria: ["a"], covers: [], files_hint: [], est_loc: 10, depends_on: [], order: 1, ...(repo ? { repo } : {}) });

describe("validateChildRepos", () => {
  it("takes a child with no repo, or one of the ticket's repositories in any case", () => {
    expect(validateChildRepos([child(), child("Acme/Backend")], ["acme/app", "acme/backend"])).toEqual([]);
  });

  it("refuses a repository that is not the ticket's, without repeating the model's words", () => {
    expect(validateChildRepos([child("acme/app"), child("evil/other")], ["acme/app"])).toEqual(["child 2 names a repository that is not one of this ticket's repositories"]);
  });
});

describe("childRepoOf", () => {
  it("is the candidate's own spelling, or null when the child names none", () => {
    expect(childRepoOf(child("ACME/backend"), ["acme/Backend"])).toBe("acme/Backend");
    expect(childRepoOf(child(), ["acme/app"])).toBeNull();
    expect(childRepoOf(child("x/y"), ["acme/app"])).toBeNull();
  });
});

describe("umbrellaState", () => {
  const part = (state: string, pr: "none" | "open" | "merged" = "none", waiting = false) => ({ state, pr, waiting });

  it("is null until a part starts", () => {
    expect(umbrellaState([part("draft"), part("draft")])).toBeNull();
    expect(umbrellaState([])).toBeNull();
  });

  it("is in progress once a part runs, and blocked while a part waits on a person", () => {
    expect(umbrellaState([part("implementing"), part("draft")])).toBe("in_progress");
    expect(umbrellaState([part("escalated", "none", true), part("implementing")])).toBe("blocked");
  });

  it("is in review when every part has a PR, and done only when every part merged", () => {
    expect(umbrellaState([part("awaiting_ship", "open"), part("reviewing_memory", "merged")])).toBe("in_review");
    expect(umbrellaState([part("closed", "merged"), part("reviewing_memory", "merged")])).toBe("done");
    expect(umbrellaState([part("closed", "merged"), part("implementing")])).toBe("in_progress");
  });
});
