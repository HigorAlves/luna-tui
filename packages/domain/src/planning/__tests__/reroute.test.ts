import { describe, expect, it } from "vitest";

import { homeFromTriage, rerouteChoice } from "../reroute.ts";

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
