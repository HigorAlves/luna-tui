import { describe, expect, it } from "vitest";

import { DEFAULT_SLACK_SETTINGS, SlackSettings, patchSlackSettings } from "../slack-settings.ts";

describe("the slack settings area", () => {
  it("has every value with nothing stored", () => {
    expect(DEFAULT_SLACK_SETTINGS).toMatchObject({ vips: [], muted: [], p0Keywords: ["incident", "outage"], quietHours: null, replyClocks: { P0: 600, P1: 1800, P2: 3600, P3: 3600 }, markRead: false, scope: "opted_in", workspaces: {}, digest: null, imported: null });
  });

  it("takes a part, replaces what it names and keeps the rest", () => {
    const next = patchSlackSettings({ ...DEFAULT_SLACK_SETTINGS, vips: ["@cto"], notes: "short" }, { vips: ["@marta"], replyClocks: { P0: null }, quietHours: { start: "22:00", end: "08:00" } });
    expect(next).toMatchObject({ vips: ["@marta"], notes: "short", replyClocks: { P0: null, P1: 1800 }, quietHours: { start: "22:00", end: "08:00" } });
    expect(patchSlackSettings(next, { quietHours: null }).quietHours).toBeNull();
  });

  it("merges the workspaces by team id, and null takes one out", () => {
    const one = patchSlackSettings(DEFAULT_SLACK_SETTINGS, { workspaces: { T1: { vips: ["@a"] }, T2: { markRead: true } } });
    expect(patchSlackSettings(one, { workspaces: { T1: null } }).workspaces).toEqual({ T2: { markRead: true } });
    expect(patchSlackSettings(one, { workspaces: { T1: { muted: ["#x"] } } }).workspaces).toEqual({ T1: { muted: ["#x"] }, T2: { markRead: true } });
  });

  it("refuses an unknown key, a host, a bad clock, a channel that is a name, and the machine's own stamp", () => {
    for (const part of [{ host: "evil.example" }, { digest: { workspace: "T1", at: "25:00" } }, { incidents: { workspace: "T1", channel: "#ops" } }, { imported: null }, { workspaces: { acme: {} } }, { workspaces: { T1: { token: "x" } } }])
      expect(() => patchSlackSettings(DEFAULT_SLACK_SETTINGS, part), JSON.stringify(part)).toThrow();
  });

  it("parses what it wrote", () => {
    const full = patchSlackSettings(DEFAULT_SLACK_SETTINGS, { digest: { workspace: "T1", channel: null, at: "08:30" }, bot: { workspace: "T1", channel: "C1" } });
    expect(SlackSettings.parse(JSON.parse(JSON.stringify(full)))).toEqual(full);
  });
});
