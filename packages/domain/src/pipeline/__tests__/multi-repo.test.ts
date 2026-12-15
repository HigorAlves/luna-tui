import { describe, expect, it } from "vitest";

import { childRepoOf, inferChildRepos, planOnlyIn, repoKindOf, reposPlanReaches, umbrellaState, validateChildRepos } from "../multi-repo.ts";

const child = (repo?: string) => ({ title: "t", goal: "g", acceptance_criteria: ["a"], covers: [], files_hint: [], est_loc: 10, depends_on: [], order: 1, ...(repo ? { repo } : {}) });

describe("inferChildRepos", () => {
  const candidates = ["orchidsoftwaresolutions/gatherapi", "orchidsoftwaresolutions/gatherapp"];
  const own = "orchidsoftwaresolutions/gatherapp";
  it("gives a part with no repo the repository its files name, and the card's own repository otherwise (GATHERAPP-4)", () => {
    const api = { ...child(), files_hint: ["gatherapi/routes/v1/agency/cases.py", "tests/test_release_forms_source.py"] };
    const app = { ...child(), files_hint: ["src/features/documents/case-records/lib/records-view.ts"] };
    expect(inferChildRepos([api, app], candidates, own).map((c) => c.repo)).toEqual(["orchidsoftwaresolutions/gatherapi", own]);
  });

  it("keeps a repo the decomposer named, and leaves a single-repository split alone", () => {
    const named = { ...child("orchidsoftwaresolutions/gatherapp"), files_hint: ["gatherapi/x.py"] };
    expect(inferChildRepos([named], candidates, own)[0]!.repo).toBe("orchidsoftwaresolutions/gatherapp");
    expect(inferChildRepos([{ ...child(), files_hint: ["gatherapi/x.py"] }], ["acme/one"], "acme/one")[0]!.repo).toBeUndefined();
  });
});

describe("inferChildRepos with the repositories' folders", () => {
  const candidates = ["orchidsoftwaresolutions/gatherapi", "orchidsoftwaresolutions/gatherapp"];
  const folders = { "orchidsoftwaresolutions/gatherapi": ["gatherapi", "migrations", "tests", "docs"], "orchidsoftwaresolutions/gatherapp": ["src", "e2e", "public", "docs"] };
  it("gives a part the one repository whose own top-level folder holds all its files (GATHERAPP-6)", () => {
    const app = { ...child(), files_hint: ["src/components/billing/ExportBillingCsvModal.tsx"] };
    const api = { ...child(), files_hint: ["migrations/versions/x.py", "tests/test_x.py"] };
    expect(inferChildRepos([app, api], candidates, "orchidsoftwaresolutions/gatherapi", folders).map((c) => c.repo)).toEqual(["orchidsoftwaresolutions/gatherapp", "orchidsoftwaresolutions/gatherapi"]);
  });
  it("reads a folder both repositories have as no answer", () => {
    expect(inferChildRepos([{ ...child(), files_hint: ["docs/a.md"] }], candidates, null, folders)[0]!.repo).toBeUndefined();
  });
});

describe("validateChildRepos when every part must name its repository", () => {
  const candidates = ["acme/app", "acme/backend"];
  const folders = { "acme/app": ["src"], "acme/backend": ["api"] };
  it("refuses a part with no repo whose files name no repository, and lets one through whose files do (GATHERAPP-6)", () => {
    const none = child();
    const byFiles = { ...child(), files_hint: ["api/routes.py"] };
    expect(validateChildRepos([child("acme/app"), none, byFiles], candidates, folders)).toEqual(["part 2 names no repository"]);
  });
  it("refuses a part whose files are all in another repository than the one it names", () => {
    expect(validateChildRepos([{ ...child("acme/app"), files_hint: ["api/routes.py"] }], candidates, folders)).toEqual(["part 1 names acme/app, but its files are in acme/backend"]);
  });
});

describe("repoKindOf", () => {
  it("names the stack from the root's manifests", () => {
    expect(repoKindOf({ files: ["package.json", "next.config.ts"], packageJson: JSON.stringify({ dependencies: { next: "15", react: "19" } }) })).toBe("Node: next, react");
    expect(repoKindOf({ files: ["requirements.txt", "app.py"], python: "Flask==3.0\nSQLAlchemy==2\n" })).toBe("Python: flask, sqlalchemy");
    expect(repoKindOf({ files: ["go.mod"] })).toBe("Go");
    expect(repoKindOf({ files: ["README.md"] })).toBe("");
  });
  it("reads a broken package.json as Node with no framework", () => {
    expect(repoKindOf({ files: ["package.json"], packageJson: "{" })).toBe("Node");
  });
});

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

describe("reposPlanReaches", () => {
  const candidates = ["OrchidSoftwareSolutions/gatherapi", "OrchidSoftwareSolutions/gatherapp"];
  const own = "OrchidSoftwareSolutions/gatherapp";

  it("finds another repository named by a step title (GR-1606: one plan with a `gatherapi:` step)", () => {
    const steps = [
      { title: "gatherapi: send `source` on each Release Forms document", touchpoints: ["gatherapi/routes/v1/agency/cases.py", "tests/test_release_forms_source.py"] },
      { title: "gatherapp: make Particle detection ignore case", touchpoints: ["src/features/documents/case-records/lib/records-view.ts"] },
    ];
    expect(reposPlanReaches(steps, candidates, own)).toEqual(candidates);
  });

  it("finds another repository from a touchpoint under its folder name alone", () => {
    const steps = [{ title: "Send the source", touchpoints: ["gatherapi/routes/v1/agency/cases.py"] }, { title: "Show it", files: ["src/app.tsx"] }];
    expect(reposPlanReaches(steps, candidates, own)).toEqual(candidates);
  });

  it("finds nothing when every step stays in the card's own repository", () => {
    expect(reposPlanReaches([{ title: "gatherapp: one change", touchpoints: ["src/a.ts"] }], candidates, own)).toEqual([]);
  });

  it("finds nothing for a ticket with one repository", () => {
    expect(reposPlanReaches([{ title: "gatherapi: x", touchpoints: ["gatherapi/a.py"] }], [own], own)).toEqual([]);
  });
});

describe("planOnlyIn", () => {
  const candidates = ["orchidsoftwaresolutions/gatherapi", "orchidsoftwaresolutions/gatherapp"];
  const own = "orchidsoftwaresolutions/gatherapp";
  it("is the other repository when every step reaches it and none is the card's own (GATHERAPP-6: a backend change taken in on the app)", () => {
    const steps = [{ title: "gatherapi: add the QuickBooks columns", touchpoints: ["gatherapi/routes/billing.py"] }, { title: "Test the export", touchpoints: ["gatherapi/tests/test_export.py"] }];
    expect(planOnlyIn(steps, candidates, own)).toBe("orchidsoftwaresolutions/gatherapi");
  });

  it("is none when a step stays in the card's own repository, or a step names no repository at all", () => {
    expect(planOnlyIn([{ title: "gatherapi: send source", touchpoints: ["gatherapi/x.py"] }, { title: "gatherapp: show it", touchpoints: ["src/x.ts"] }], candidates, own)).toBeNull();
    expect(planOnlyIn([{ title: "Show the source", touchpoints: ["src/x.ts"] }], candidates, own)).toBeNull();
    expect(planOnlyIn([{ title: "gatherapi: x", touchpoints: ["gatherapi/x.py"] }], ["acme/one"], "acme/one")).toBeNull();
  });
});
