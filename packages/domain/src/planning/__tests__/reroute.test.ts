import { describe, expect, it } from "vitest";

import { answerNamesRepository, asksWhichRepository, homeFromTriage, rerouteChoice } from "../reroute.ts";

const api = { slug: "orchid/gatherapi", path: "/repos/gatherapi" };
const app = { slug: "orchid/gatherapp", path: "/repos/gatherapp" };
const web = { slug: "orchid/gatherweb", path: "/repos/gatherweb" };

describe("rerouteChoice", () => {
  it("moves a card out of scope for its repository to the one other repository of its Jira project (GR-1545: gatherapi to gatherapp)", () => {
    expect(rerouteChoice({ current: api.path, candidates: [api, app], text: "re-route the ticket to the frontend repo" })).toEqual({ kind: "move", to: app });
  });

  it("archives as before when the Jira project has no other repository with a checkout", () => {
    expect(rerouteChoice({ current: api.path, candidates: [], text: "" })).toEqual({ kind: "archive" });
    expect(rerouteChoice({ current: api.path, candidates: [api, { slug: app.slug, path: null }], text: "" })).toEqual({ kind: "archive" });
  });

  it("takes the repository the words name when there are several, and asks with the choices when they name none or several", () => {
    expect(rerouteChoice({ current: api.path, candidates: [api, app, web], text: "this belongs in gatherapp" })).toEqual({ kind: "move", to: app });
    expect(rerouteChoice({ current: api.path, candidates: [api, app, web], text: "the frontend repo" })).toEqual({ kind: "ask", choices: [app.slug, web.slug] });
    expect(rerouteChoice({ current: api.path, candidates: [api, app, web], text: "gatherapp or gatherweb" })).toEqual({ kind: "ask", choices: [app.slug, web.slug] });
  });
});

describe("homeFromTriage", () => {
  it("moves the card to the one other repository of its board that triage names (GATHERAPP-6: a backend change taken in on the app)", () => {
    expect(homeFromTriage({ current: app.path, candidates: [api, app], named: ["orchid/gatherapi"] })).toEqual(api);
    // By its short name, in any case.
    expect(homeFromTriage({ current: app.path, candidates: [api, app], named: ["GatherAPI"] })).toEqual(api);
  });

  it("keeps the card where it is when triage names its own repository, several, none, or one with no checkout", () => {
    expect(homeFromTriage({ current: app.path, candidates: [api, app], named: ["orchid/gatherapp"] })).toBeNull();
    expect(homeFromTriage({ current: app.path, candidates: [api, app], named: ["orchid/gatherapi", "orchid/gatherapp"] })).toBeNull();
    expect(homeFromTriage({ current: app.path, candidates: [api, app], named: [] })).toBeNull();
    expect(homeFromTriage({ current: app.path, candidates: [{ ...api, path: null }, app], named: ["orchid/gatherapi"] })).toBeNull();
    expect(homeFromTriage({ current: app.path, candidates: [api, app], named: ["orchid/unknown"] })).toBeNull();
  });
});

describe("asksWhichRepository", () => {
  const gatherapp6 =
    "The repo at /work is a Next.js/Vitest frontend with no billing export backend. Is the target backend repository the one to design and test in, or should the criteria be reworded for the frontend?";

  it("finds a planning question about which repository to use (GATHERAPP-6)", () => {
    expect(asksWhichRepository({ current: app.path, candidates: [api, app], text: gatherapp6 })).toBe(true);
  });

  it("finds a test designer's question that proposes moving criteria to another repository of the board (GATHERAPP-6, second round)", () => {
    const api = { slug: "orchidsoftwaresolutions/gatherapi", path: "/repos/gatherapi" };
    const app = { slug: "orchidsoftwaresolutions/gatherapp", path: "/repos/gatherapp" };
    const text = [
      "C1–C18 are backend behaviour (export.csv route, Stripe fees, CSV rows) that belongs in orchidsoftwaresolutions/gatherapi (pytest); /work is gatherapp (Next.js, vitest), where only C19 can be tested, and S1–S3 already cover it.",
      "Should C1–C18 be moved to a gatherapi part of the ticket, so that this gatherapp part keeps only C19 (already covered by S1–S3)?",
    ].join("\n");
    expect(asksWhichRepository({ current: app.path, candidates: [api, app], text })).toBe(true);
  });

  it("finds a question that names another repository of the board", () => {
    expect(asksWhichRepository({ current: app.path, candidates: [api, app], text: "Should this change go to gatherapi?" })).toBe(true);
  });

  it("finds nothing on a card whose board has one repository, or in a question about the code", () => {
    expect(asksWhichRepository({ current: app.path, candidates: [app], text: gatherapp6 })).toBe(false);
    expect(asksWhichRepository({ current: app.path, candidates: [api, app], text: "Should an empty export return 204 or an empty CSV?" })).toBe(false);
    expect(asksWhichRepository({ current: app.path, candidates: [api, app], text: "Which frontend route shows the export button?" })).toBe(false);
  });
});

describe("answerNamesRepository", () => {
  it("names the one other repository of the board the answer names, by name or by slug", () => {
    expect(answerNamesRepository({ current: app.path, candidates: [api, app, web], text: "Plan it in GatherAPI.", asked: "" })).toEqual(api);
    expect(answerNamesRepository({ current: app.path, candidates: [api, app, web], text: "use orchid/gatherweb", asked: "" })).toEqual(web);
  });

  it("takes the one other repository when a which-repository question gets an answer that points away from this one (GATHERAPP-6)", () => {
    const asked = "Is the target backend repository the one to design and test in?";
    const text = "Re-run this ticket against the backend repository that serves /api/v1/admin/billing/export.csv. Keep C1–C21 as written.";
    expect(answerNamesRepository({ current: app.path, candidates: [api, app], text, asked })).toEqual(api);
  });

  it("names none when the answer names several, only this one, one with no checkout, or answers a question about the code", () => {
    expect(answerNamesRepository({ current: app.path, candidates: [api, app, web], text: "gatherapi and gatherweb", asked: "" })).toBeNull();
    expect(answerNamesRepository({ current: app.path, candidates: [api, app], text: "stay in gatherapp", asked: "Which repository?" })).toBeNull();
    expect(answerNamesRepository({ current: app.path, candidates: [{ slug: api.slug, path: null }, app], text: "gatherapi", asked: "" })).toBeNull();
    expect(answerNamesRepository({ current: app.path, candidates: [api, app], text: "return an empty CSV from the backend repository", asked: "Should an empty export return 204?" })).toBeNull();
    expect(answerNamesRepository({ current: app.path, candidates: [api, app, web], text: "the backend repository", asked: "Which repository?" })).toBeNull();
  });
});
