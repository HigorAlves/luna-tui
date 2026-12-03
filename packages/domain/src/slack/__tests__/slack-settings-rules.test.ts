import { DEFAULT_SLACK_SETTINGS, type SlackSettings, patchSlackSettings } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { RULES_TEMPLATE, applyRules, inQuietHours, parseRules, vipOf } from "../slack-rules.ts";
import { rulesOf, settingsOfRules } from "../slack-settings-rules.ts";

const settings = (part: object): SlackSettings => patchSlackSettings(DEFAULT_SLACK_SETTINGS, part);
const NOW = new Date(2026, 9, 28, 12, 0);
const message = (over: object = {}) => ({ author: { id: "U2", name: "marta", isBot: false }, text: "hello", channel: { id: "C1", name: "eng" }, mentionsMe: false, isOwn: false, matched: [] as string[], watches: [], ...over });

describe("the rules of one workspace", () => {
  it("are the rules of all with the workspace's lists added and its single values in their place", () => {
    const s = settings({
      vips: ["@cto"], muted: ["#random"], p0Keywords: ["Outage"], notes: "all", markRead: false, quietHours: { start: "22:00", end: "08:00" }, replyClocks: { P0: 60 },
      workspaces: { T1: { vips: ["U9"], muted: ["C7"], p0Keywords: ["sev1"], notes: "one", markRead: true, scope: "all", quietHours: null, replyClocks: { P1: null } } },
    });
    const one = rulesOf(s, "T1");
    expect(one).toMatchObject({ vips: ["cto", "u9"], muted: ["random", "c7"], p0Keywords: ["outage", "sev1"], notes: "one", quietHours: null, sla: { P0: 60, P1: null, P2: 3600, P3: 3600 } });
    expect([one.markRead, one.scope]).toEqual([true, "all"]);
    const two = rulesOf(s, "T2");
    expect(two).toMatchObject({ vips: ["cto"], muted: ["random"], p0Keywords: ["outage"], notes: "all", quietHours: { start: 22 * 60, end: 8 * 60 }, sla: { P0: 60, P1: 1800 } });
    expect([two.markRead, two.scope]).toEqual([false, "opted_in"]);
  });

  it("carry the workspace's own learned priors", () => {
    expect(rulesOf(DEFAULT_SLACK_SETTINGS, "T1", { U2: { direction: "lowered", n: 3 } }).learned).toEqual({ U2: { direction: "lowered", n: 3 } });
  });

  it("a user id that is a VIP of one workspace is nobody on another", () => {
    const s = settings({ workspaces: { T1: { vips: ["U9"] } } });
    expect(vipOf(rulesOf(s, "T1"), { id: "U9", name: "x", isBot: false })).toBe(true);
    expect(vipOf(rulesOf(s, "T2"), { id: "U9", name: "x", isBot: false })).toBe(false);
  });

  it("wrap quiet hours across midnight as the file's did", () => {
    const rules = rulesOf(settings({ quietHours: { start: "22:00", end: "08:00" } }), "T1");
    expect(inQuietHours(rules, new Date(2026, 9, 28, 23, 0))).toBe(true);
    expect(inQuietHours(rules, NOW)).toBe(false);
  });
});

describe("precedence", () => {
  const rules = rulesOf(settings({ vips: ["@marta"], muted: ["#eng-noise"], p0Keywords: ["outage"] }), "T1");
  const watch = { id: "w", kind: "keyword" as const, value: "luna", label: "luna", channels: [], enabled: true, builtin: false, priority: "P2" as const, createdAt: "" };

  it("your own message first, then a muted channel: whoever wrote it and whatever it says", () => {
    expect(applyRules(message({ isOwn: true, text: "outage" }), rules, NOW)).toEqual({ drop: true, reason: "own" });
    expect(applyRules(message({ channel: { id: "C8", name: "eng-noise" }, text: "outage" }), rules, NOW)).toEqual({ drop: true, reason: "muted" });
  });
  it("the most urgent floor of the keyword, the VIP and the watch", () => {
    const at = (over: object) => (applyRules(message(over), rules, NOW) as { floor: string | null }).floor;
    expect(at({ text: "an outage", matched: ["keyword:luna"], watches: [watch] })).toBe("P0");
    expect(at({ matched: ["keyword:luna"], watches: [watch] })).toBe("P1");
    expect(at({ author: { id: "U3", name: "ana", isBot: false }, matched: ["keyword:luna"], watches: [watch] })).toBe("P2");
    expect(at({ author: { id: "U3", name: "ana", isBot: false } })).toBeNull();
  });
  it("an app's message is settled by the rules, at that floor", () => {
    expect(applyRules(message({ author: { id: "UB", name: "bot", isBot: true }, text: "outage" }), rules, NOW)).toMatchObject({ drop: false, triage: { priority: "P0", by: "rules" } });
  });
});

describe("the old rules file as settings", () => {
  it("reads every section the file had, and the template as the defaults", () => {
    const part = settingsOfRules(parseRules(`## VIPs\n- @CTO\n- U9\n## Muted channels\n- #random\n## Always P0 keywords\n- Sev1\n## Quiet hours\n22:00-08:00\n## SLA\n- P0: 5m\n- P3: off\n## Notes\nShort replies.\n`));
    expect(settings(part)).toMatchObject({ vips: ["cto", "u9"], muted: ["random"], p0Keywords: ["sev1"], quietHours: { start: "22:00", end: "08:00" }, replyClocks: { P0: 300, P1: 1800, P2: 3600, P3: null }, notes: "Short replies." });
    expect(settings(settingsOfRules(parseRules(RULES_TEMPLATE)))).toEqual(DEFAULT_SLACK_SETTINGS);
  });
  it("means the same rules after the import as the file did", () => {
    const file = parseRules(`## VIPs\n- @cto\n## Quiet hours\n7:30-9:05\n## SLA\n- P1: 90\n`);
    const { markRead: _m, scope: _s, ...rules } = rulesOf(settings(settingsOfRules(file)), "T1");
    expect(rules).toEqual(file);
  });
  it("drops what the settings would refuse, never the whole import", () => {
    const part = settingsOfRules(parseRules(`## VIPs\n- ${"x".repeat(300)}\n- @cto\n## Quiet hours\n25:00-99:99\n## SLA\n- P0: 0\n## Notes\n${"n".repeat(9000)}\n`));
    const s = settings(part);
    expect(s.vips).toEqual(["cto"]);
    expect(s.quietHours).toBeNull();
    expect(s.replyClocks.P0).toBe(600);
    expect(s.notes.length).toBe(4000);
  });
});
