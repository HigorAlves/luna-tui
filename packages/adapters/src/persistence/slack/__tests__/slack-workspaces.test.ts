import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import type { SlackItemRow } from "@hardness/domain/slack";
import { PgSlackStore } from "../slack-store.ts";
import { PgDraftStore } from "../slack-drafts.ts";
import { PgSlackWorkspaces } from "../slack-workspaces.ts";
import { AddSlackClearedCards1795630000000 } from "../../migrations/1795630000000-AddSlackClearedCards.ts";
import { AddSlackItemUndo1795620000000 } from "../../migrations/1795620000000-AddSlackItemUndo.ts";
import { AddSlackLearned1795610000000 } from "../../migrations/1795610000000-AddSlackLearned.ts";
import { AddSlackWorkspaces1795600000000 } from "../../migrations/1795600000000-AddSlackWorkspaces.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate slack_items, slack_watches, slack_drafts, slack_workspaces, slack_learned");
});

const row = (id: string, over: Partial<SlackItemRow> = {}): SlackItemRow => ({
  id, kind: "mention", channel: { id: "C1", name: "eng", kind: "channel" }, author: { id: "U2", name: "marta", isBot: false }, text: "hello", threadTs: null, context: [], permalink: "https://acme.slack.com/archives/C1/p1",
  ts: "2026-10-28T10:00:00.000Z", slackTs: "17.000000", matched: ["me"], count: 1, replies: 0, youReplied: false, seenAt: null, doneAt: null, snoozedUntil: null, reopenedAt: null, triage: null,
  linked: { pr: null, taskId: null }, arrivedAt: "2026-10-28T10:00:00.000Z", repliedAt: null, ...over,
});
const identity = (team: string, host = "acme") => ({ teamId: team, teamName: host, url: `https://${host}.slack.com/`, userId: "U1", userName: "higor" });

describe("slack items per workspace", () => {
  it("keeps the same channel and message on two workspaces as two items, each seen only by its own store", async () => {
    const [one, two] = [new PgSlackStore(db, "T1"), new PgSlackStore(db, "T2")];
    await one.save([row("T1:C1:17.5", { text: "from one" })]);
    await two.save([row("T2:C1:17.5", { text: "from two", slackTs: "99.000000" })]);
    expect((await one.items(new Date(0))).map((r) => [r.id, r.workspace, r.text])).toEqual([["T1:C1:17.5", "T1", "from one"]]);
    expect(await one.item("T2:C1:17.5")).toBeNull();
    expect(await one.latestTs()).toBe("17.000000");
    expect(await two.latestTs()).toBe("99.000000");
    expect((await new PgSlackStore(db).items(new Date(0))).length).toBe(2);
    expect((await one.metricRows(new Date(0))).length).toBe(1);
  });

  it("prunes only its own items", async () => {
    const done = { doneAt: "2026-01-01T00:00:00.000Z" };
    await new PgSlackStore(db, "T1").save([row("T1:C1:17.5", done)]);
    await new PgSlackStore(db, "T2").save([row("T2:C1:17.5", done)]);
    expect((await new PgSlackStore(db, "T1").prune(new Date(), null)).items).toBe(1);
    expect(await new PgSlackStore(db, "T2").item("T2:C1:17.5")).not.toBeNull();
  });

  it("finds a thread by its workspace, and without one only when a single workspace has it", async () => {
    const all = new PgSlackStore(db);
    await new PgSlackStore(db, "T1").save([row("T1:C1:17.5")]);
    expect((await all.thread({ workspace: null, channel: "C1", root: "17.5" }))?.id).toBe("T1:C1:17.5");
    await new PgSlackStore(db, "T2").save([row("T2:C1:17.5")]);
    expect(await all.thread({ workspace: null, channel: "C1", root: "17.5" })).toBeNull();
    expect((await all.thread({ workspace: "T2", channel: "C1", root: "17.5" }))?.id).toBe("T2:C1:17.5");
  });

  it("keeps the same watch on two workspaces, and never one workspace's twice", async () => {
    const [one, two] = [new PgSlackStore(db, "T1"), new PgSlackStore(db, "T2")];
    const watch = { kind: "keyword" as const, value: "luna", label: "luna", channels: [], priority: null };
    const mine = await one.addWatch(watch);
    const theirs = await two.addWatch(watch);
    expect(mine.workspace).toBe("T1");
    await expect(one.addWatch(watch)).rejects.toThrow();
    expect((await one.watches()).map((w) => w.id)).toEqual([mine.id]);
    expect(await one.patchWatch(theirs.id, { enabled: false })).toBeNull();
    await one.deleteWatch(theirs.id);
    expect((await two.watches()).length).toBe(1);
  });
});

describe("a workspace's own state", () => {
  it("keeps each workspace's cursors apart across a restart", async () => {
    const states = new PgSlackWorkspaces(db);
    await states.known(identity("T1"), "env-slack", "100.000000");
    await states.known(identity("T2", "beta"), "c-2", "100.000000");
    await states.saveCursors("T2", { sinceTs: "900.000000", readToTs: "901.000000", channels: { C1: "899.000000" }, polledAt: new Date("2026-10-28T10:00:00Z") });
    const again = new PgSlackWorkspaces(db);
    expect(await again.get("T1")).toMatchObject({ startedTs: "100.000000", sinceTs: null, readToTs: null, channels: {}, polledAt: null });
    expect(await again.get("T2")).toMatchObject({ sinceTs: "900.000000", readToTs: "901.000000", channels: { C1: "899.000000" } });
  });

  it("is started once: seen again, it keeps where it started and its cursors, and takes the new name", async () => {
    const states = new PgSlackWorkspaces(db);
    await states.known(identity("T1"), "env-slack", "100.000000");
    await states.saveCursors("T1", { sinceTs: "900.000000", readToTs: null, channels: {}, polledAt: null });
    await states.known({ ...identity("T1"), teamName: "Acme Inc" }, "c-9", "500.000000");
    expect(await states.get("T1")).toMatchObject({ name: "Acme Inc", credential: "c-9", startedTs: "100.000000", sinceTs: "900.000000" });
  });

  it("a removed workspace is marked, and comes back unmarked when it is known again", async () => {
    const states = new PgSlackWorkspaces(db);
    await states.known(identity("T1"), "env-slack", "1.0");
    await states.remove("T1", new Date("2026-10-28T10:00:00Z"));
    await states.remove("T1", new Date("2026-11-28T10:00:00Z"));
    expect((await states.get("T1"))?.removedAt?.toISOString()).toBe("2026-10-28T10:00:00.000Z");
    await states.known(identity("T1"), "env-slack", "1.0");
    expect((await states.get("T1"))?.removedAt).toBeNull();
  });

  it("claims the digest once a day, per workspace", async () => {
    const states = new PgSlackWorkspaces(db);
    await states.known(identity("T1"), "env-slack", "1.0");
    await states.known(identity("T2"), "c-2", "1.0");
    expect(await Promise.all([states.claimDigest("T1", "2026-10-28"), states.claimDigest("T1", "2026-10-28"), states.claimDigest("T2", "2026-10-28")])).toEqual(expect.arrayContaining([true, false, true]));
    expect(await states.claimDigest("T1", "2026-10-28")).toBe(false);
    expect(await states.claimDigest("T1", "2026-10-29")).toBe(true);
  });

  it("learns per workspace: repeats count up, a flip starts again, and unlearn takes one back", async () => {
    const states = new PgSlackWorkspaces(db);
    await states.learn("T1", "U2", "lowered", "@marta");
    await states.learn("T1", "U2", "lowered", "@marta");
    await states.learn("T2", "U2", "raised", "@marta");
    expect(await states.learned("T1")).toEqual({ U2: { direction: "lowered", n: 2, label: "@marta" } });
    expect(await states.learned("T2")).toEqual({ U2: { direction: "raised", n: 1, label: "@marta" } });
    await states.unlearn("T1", "U2", "lowered");
    expect(await states.learned("T1")).toEqual({ U2: { direction: "lowered", n: 1, label: "@marta" } });
    await states.unlearn("T1", "U2", "lowered");
    expect(await states.learned("T1")).toEqual({});
    await states.learn("T1", "U2", "lowered", "@marta");
    await states.learn("T1", "U2", "raised", "@marta");
    expect(await states.learned("T1")).toEqual({ U2: { direction: "raised", n: 1, label: "@marta" } });
  });
});

describe("rows from before several workspaces", () => {
  it("the configured workspace takes them: items, their drafts and the watches, with the workspace in the id", async () => {
    const old = new PgSlackStore(db);
    await old.save([row("C1:17.5"), row("C1:18.5", { permalink: "" }), row("C1:19.5", { permalink: "https://other.slack.com/archives/C1/p1" })]);
    await old.addWatch({ kind: "keyword", value: "luna", label: "luna", channels: [], priority: null });
    await db.query(`insert into slack_drafts (thread, channel, thread_ts, kind, text, expires_at) values ('C1:17.5','C1','17.5','reply','draft', now())`);
    const states = new PgSlackWorkspaces(db);
    expect(await states.adopt(identity("T1"), { everything: true })).toBe(2);
    const mine = new PgSlackStore(db, "T1");
    expect((await mine.items(new Date(0))).map((r) => r.id).sort()).toEqual(["T1:C1:17.5", "T1:C1:18.5"]);
    expect((await mine.watches()).length).toBe(1);
    expect((await new PgDraftStore(db).allWaiting()).map((d) => d.thread)).toEqual(["T1:C1:17.5"]);
    expect(await old.item("C1:19.5")).not.toBeNull();
    expect(await states.adopt(identity("T1"), { everything: true })).toBe(0);
  });

  it("a workspace that was not the configured one takes only the rows whose address is its own", async () => {
    const old = new PgSlackStore(db);
    await old.save([row("C1:17.5"), row("C1:18.5", { permalink: "" })]);
    expect(await new PgSlackWorkspaces(db).adopt(identity("T2", "beta"), { everything: false })).toBe(0);
    expect(await new PgSlackWorkspaces(db).adopt(identity("T1"), { everything: false })).toBe(1);
    expect(await old.item("C1:18.5")).not.toBeNull();
  });

  it("the migrations go down to the old ids, keeping the rows from before, and up again", async () => {
    await new PgSlackStore(db).save([row("C1:1.0"), row("C1:2.0")]);
    await new PgSlackStore(db, "T1").save([row("T1:C1:17.5")]);
    await new PgSlackStore(db, "T2").save([row("T2:C1:17.5"), row("T2:C1:20.5")]);
    for (const team of ["T1", "T2"]) {
      await new PgSlackStore(db, team).addWatch({ kind: "keyword", value: "luna", label: "luna", channels: [], priority: null });
      await db.query(`insert into slack_drafts (workspace, thread, channel, thread_ts, kind, text, expires_at) values ($1, $1 || ':C1:17.5','C1','17.5','reply','draft', now())`, [team]);
    }
    const runner = db.createQueryRunner();
    const migrations = [new AddSlackWorkspaces1795600000000(), new AddSlackLearned1795610000000(), new AddSlackItemUndo1795620000000(), new AddSlackClearedCards1795630000000()];
    try {
      for (const m of [...migrations].reverse()) await m.down(runner);
      expect((await db.query("select id from slack_items order by id")).map((r: { id: string }) => r.id)).toEqual(["C1:1.0", "C1:17.5", "C1:2.0", "C1:20.5"]);
      expect((await db.query("select count(*)::int as n from slack_watches"))[0].n).toBe(1);
      expect((await db.query("select thread, status from slack_drafts order by status")).map((r: { thread: string; status: string }) => [r.thread, r.status])).toEqual([["C1:17.5", "superseded"], ["C1:17.5", "waiting"]]);
    } finally {
      for (const m of migrations) await m.up(runner);
      await runner.release();
    }
    expect((await db.query("select distinct workspace from slack_items")).map((r: { workspace: string }) => r.workspace)).toEqual([""]);
    expect(await new PgSlackWorkspaces(db).adopt(identity("T1"), { everything: true })).toBe(4);
  });
});
