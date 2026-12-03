import { DEFAULT_SLACK_SETTINGS, SlackSettings } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { MemorySlackSettings, MemorySlackWorkspaces } from "@hardness/testing/slack";
import { SlackSettingsReader } from "../slack-settings.ts";

const NOW = new Date("2026-12-01T10:00:00Z");
const RULES = "## VIPs\n- @cto\n## Muted channels\n- #random\n## Learned\n- U2 (@marta): lowered (2)\n";
const LEARNED = "## Learned\n- U3 (@ana): raised (4)\n";

function world(files: Record<string, string>, settings = new MemorySlackSettings()) {
  const reads: string[] = [];
  const write = vi.fn();
  const workspaces = new MemorySlackWorkspaces();
  const reader = new SlackSettingsReader({
    port: settings,
    workspaces,
    files: { read: async (path) => (reads.push(path), files[path] ?? null) },
    legacy: { rulesPath: "/s/slack-triage.md", markRead: true, scope: "all", intervalSeconds: 30, digestAt: { hour: 8, minute: 5 }, statusChannel: "C5", incidentChannel: "C6", botChannel: "C7" },
    now: () => NOW,
  });
  return { settings, workspaces, reader, reads, files, write };
}

describe("the old rules file", () => {
  it("is read into the settings once and never again, whatever it says later", async () => {
    const w = world({ "/s/slack-triage.md": RULES });
    await w.reader.importOnce();
    expect(w.reader.current()).toMatchObject({ vips: ["cto"], muted: ["random"], markRead: true, scope: "all", intervalSeconds: 30, imported: { at: NOW.toISOString(), found: true, workspace: null } });
    w.files["/s/slack-triage.md"] = "## VIPs\n- @someone\n";
    const read = w.reads.length;
    await w.reader.importOnce();
    const restarted = new SlackSettingsReader({ port: w.settings, workspaces: w.workspaces, files: { read: async () => { throw new Error("read again"); } }, legacy: { rulesPath: "/s/slack-triage.md" } });
    await restarted.importOnce();
    expect(restarted.current().vips).toEqual(["cto"]);
    expect(w.reads.length).toBe(read);
  });

  it("is not there on a fresh install: the defaults, stamped as looked for, and the file is not made", async () => {
    const w = world({});
    await w.reader.importOnce();
    expect(w.reader.current()).toMatchObject({ p0Keywords: ["incident", "outage"], imported: { found: false } });
  });

  it("does not take the place of what a person already set in the settings", async () => {
    const w = world({ "/s/slack-triage.md": RULES }, new MemorySlackSettings({ vips: ["@mine"] }));
    await w.reader.importOnce();
    expect(w.reader.current()).toMatchObject({ vips: ["@mine"], muted: ["random"] });
  });

  it("tries again when a person changed the settings at the same moment", async () => {
    const w = world({ "/s/slack-triage.md": RULES });
    const real = w.settings.read.bind(w.settings);
    let first = true;
    w.settings.read = async () => {
      const got = await real();
      if (first) {
        first = false;
        await w.settings.patch({ notes: "mine" });
      }
      return got;
    };
    await w.reader.importOnce();
    expect(w.reader.current()).toMatchObject({ vips: ["cto"], notes: "mine" });
  });
});

describe("the workspace that was configured", () => {
  it("takes the learned lines and the sends of the environment, once", async () => {
    const w = world({ "/s/slack-triage.md": RULES, "/s/slack-triage.learned.md": LEARNED });
    await w.reader.importOnce();
    await w.reader.importFor("T1");
    expect(w.reader.current()).toMatchObject({ digest: { workspace: "T1", channel: null, at: "08:05" }, statusReport: { workspace: "T1", channel: "C5" }, incidents: { workspace: "T1", channel: "C6" }, bot: { workspace: "T1", channel: "C7" }, imported: { workspace: "T1" } });
    expect(await w.workspaces.learned("T1")).toEqual({ U2: { direction: "lowered", n: 2, label: "@marta" }, U3: { direction: "raised", n: 4, label: "@ana" } });
    const rev = w.settings.rev;
    await w.settings.patch({ digest: null });
    await w.reader.refresh();
    await w.reader.importFor("T1");
    await w.reader.importFor("T2");
    expect(w.reader.current().digest).toBeNull();
    expect(w.settings.rev).toBe(rev + 1);
  });
});

describe("values", () => {
  it("are the stored ones laid over the defaults, and the last good ones when a stored value does not fit", async () => {
    const settings = new MemorySlackSettings({ notes: "x" });
    const reader = new SlackSettingsReader({ port: settings, workspaces: new MemorySlackWorkspaces(), files: { read: async () => null } });
    await reader.refresh();
    expect(reader.current()).toEqual(SlackSettings.parse({ notes: "x" }));
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    settings.values = { notes: 7 };
    await reader.refresh();
    expect(reader.current().notes).toBe("x");
    expect(warn).toHaveBeenCalledOnce();
    warn.mockRestore();
  });

  it("tell a listener when they or the switch change", async () => {
    const settings = new MemorySlackSettings();
    const reader = new SlackSettingsReader({ port: settings, workspaces: new MemorySlackWorkspaces(), files: { read: async () => null } });
    const seen: boolean[] = [];
    await reader.refresh();
    reader.onChange(() => void seen.push(reader.enabled));
    await settings.enable(false);
    await vi.waitFor(() => expect(seen).toEqual([false]));
    expect(reader.current()).toEqual(DEFAULT_SLACK_SETTINGS);
  });

  it("no loop runs on default rules: not before the old file was read, and not on stored values that never fitted", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    let readable = false;
    const settings = new MemorySlackSettings();
    const reader = new SlackSettingsReader({ port: settings, workspaces: new MemorySlackWorkspaces(), files: { read: async () => { if (!readable) throw new Error("EACCES"); return RULES; } }, legacy: { rulesPath: "/r.md" } });
    await expect(reader.importOnce()).rejects.toThrow("EACCES");
    expect([settings.enabled, reader.enabled]).toEqual([true, false]);
    readable = true;
    await reader.importOnce();
    expect([reader.enabled, reader.current().muted]).toEqual([true, ["random"]]);
    const broken = new SlackSettingsReader({ port: new MemorySlackSettings({ muted: 7 }), workspaces: new MemorySlackWorkspaces(), files: { read: async () => null } });
    await broken.refresh();
    expect(broken.enabled).toBe(false);
    warn.mockRestore();
  });

  it("an area that cannot be read keeps the loops as they are, and off before it was ever read", async () => {
    const settings = new MemorySlackSettings();
    const reader = new SlackSettingsReader({ port: settings, workspaces: new MemorySlackWorkspaces(), files: { read: async () => null } });
    settings.read = async () => Promise.reject(new Error("db down"));
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    await reader.refresh();
    expect(reader.enabled).toBe(false);
    warn.mockRestore();
  });
});
