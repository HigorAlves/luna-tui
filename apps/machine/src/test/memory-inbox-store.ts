// The inbox's store in memory; inbox-store.test.ts holds it to the Postgres one. `restart()` is the same rows under a new machine.
import { randomUUID } from "node:crypto";
import type { Notice } from "@hardness/contracts";

import { type InboxStore, NOTICE_DAYS } from "../application/inbox-store.ts";
import type { InboxMark } from "../domain/inbox.ts";

export function memoryInboxStore(): InboxStore & { rows: { notices: Notice[]; conditions: Map<string, Date> } } {
  const marks = new Map<string, InboxMark>();
  const conditions = new Map<string, Date>();
  const notices: Notice[] = [];
  const made = new Set<string>();
  let digest: Date | null = null;
  return {
    rows: { notices, conditions },
    marks: async () => new Map(marks),
    async mark(key, mark, ifRev) {
      if ((marks.get(key)?.rev ?? 0) !== ifRev) return null;
      const next = { ...mark, rev: ifRev + 1 };
      marks.set(key, next);
      return next;
    },
    conditions: async () => new Map(conditions),
    async settle({ entered, left, notices: fresh, at }) {
      for (const id of left) conditions.delete(id);
      for (const c of entered) if (!conditions.has(c.id)) conditions.set(c.id, c.at);
      let count = 0;
      for (const n of fresh) {
        const key = `${n.kind}|${n.ref.entity}|${n.ref.id}|${n.episode}`;
        if (made.has(key)) continue;
        made.add(key);
        notices.push({ id: randomUUID(), kind: n.kind, ref: n.ref, at: at.toISOString(), seenAt: null });
        count += 1;
      }
      return count;
    },
    notices: async (since, limit) => notices.filter((n) => since === null || Date.parse(n.at) > since.getTime()).sort((a, b) => Date.parse(a.at) - Date.parse(b.at)).slice(0, limit),
    async noticesSeen(ids, at) {
      const found = notices.filter((n) => ids.includes(n.id) && n.seenAt === null);
      for (const n of found) n.seenAt = at.toISOString();
      return found.length;
    },
    digestSeenAt: async () => digest,
    digestSeen: async (at) => void (digest = digest === null || at > digest ? at : digest),
    async prune(now) {
      const cutoff = now.getTime() - NOTICE_DAYS * 86_400_000;
      for (let i = notices.length - 1; i >= 0; i--) if (Date.parse(notices[i]!.at) < cutoff) notices.splice(i, 1);
    },
  };
}
