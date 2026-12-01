// The minute tick: a gate goes overdue, a stage passes 80% of its target, with no event to say so.
import { RUN_OR_GATE, WAITING_ON_USER } from "@hardness/contracts";
import { toTask } from "../adapters/http/serialize.ts";
import { AUTO_ARCHIVE_GATES, type SlaRow, applySlaActions } from "../application/sla-actions.ts";
import { MINUTE_MS, Ticker } from "../application/ticker.ts";
import type { Machine } from "./machine.ts";

export function startSlaTick(m: Machine): Ticker {
  const { bus } = m;
  const slaTicker = new Ticker(() => {
    void m.pipeline
      .list()
      .then((tasks) => m.slaClocks.flipped(tasks))
      .then(async (flipped) => {
        for (const { task, sla } of flipped) bus.publish({ type: "task.updated", task: toTask(task, await m.pipeline.taskUsage(task.id), sla, await m.pipeline.glance(task.id), m.pipeline.budgetOf(task)), seq: Number(task.seq) });
      })
      .then(() => m.pipeline.list())
      .then(async (tasks) => {
        // A gate past its clock reminds once; a ticket left at an intake gate past `sla.archive` is archived.
        // A card at a state that holds a stage or a gate has a gate clock only while an approval is open.
        const gated: typeof tasks = [];
        for (const task of tasks) if (RUN_OR_GATE.has(task.state) ? (await m.pipeline.approvals(task.id)).some((a) => a.decision === null) : WAITING_ON_USER.has(task.state)) gated.push(task);
        const clocks = await m.slaClocks.forAll(gated);
        const rows: SlaRow[] = [];
        for (const task of gated) {
          const sla = clocks.get(task.id) ?? null;
          const policy = await m.pipeline.policyFor(task.repoPath);
          const targets = policy.sla;
          // The diagram's `triage.sla.archive_days` (five) when the repo's sla block says nothing; 0 turns it off.
          const defaultArchive = policy.factory.triage.sla.archive_days > 0 ? policy.factory.triage.sla.archive_days * 86_400 : null;
          const archiving = AUTO_ARCHIVE_GATES.has(task.state) && (targets.archive !== undefined ? typeof targets.archive === "number" : defaultArchive !== null);
          // The plan gate also escalates to a person after the diagram's `plan.sla.escalate_days` (five); 0 turns it off.
          const escalateDays = task.state === "awaiting_approval" ? policy.factory.plan.sla.escalate_days : task.state === "awaiting_ship" ? policy.factory.ship.sla.escalate_days : 0;
          const escalateAfter = escalateDays > 0 ? escalateDays * 86_400 : null;
          if (!sla?.gate?.overdue && !archiving && escalateAfter === null) continue;
          const events = await m.pipeline.events(task.id);
          const latest = (kind: string) => {
            const found = events.filter((event) => event.kind === kind);
            return found.length ? new Date(Math.max(...found.map((event) => event.at.getTime()))) : null;
          };
          // Who the escalation names comes from CODEOWNERS (the gate's `ruleOwners`), never from the code map's own `owners`.
          const open = escalateAfter === null ? undefined : (await m.pipeline.approvals(task.id)).find((a) => a.decision === null);
          // The ship approval names the release owners its own request carries (`ship.release_owners`, else CODEOWNERS at the base ref).
          const ruleOwners = task.state === "awaiting_ship" ? { state: "ok", owners: open?.requested.releaseOwners } : (open?.requested.ruleOwners as { state?: unknown; owners?: unknown } | undefined);
          const owners = ruleOwners?.state === "ok" ? ruleOwners.owners : [];
          rows.push({ task, sla, targets, defaultArchive, escalateAfter, lastReminderAt: latest("sla.reminder"), lastEscalationAt: latest("sla.escalated"), escalateTo: Array.isArray(owners) ? owners.map(String) : [] });
        }
        await applySlaActions(rows, new Date(), { record: (id, kind, payload) => m.pipeline.record(id, kind, payload), archive: (id, reason) => m.pipeline.archive(id, reason, { onlyFrom: AUTO_ARCHIVE_GATES }) });
      })
      .catch((error: unknown) => console.warn("sla tick failed", error));
  }, MINUTE_MS);
  slaTicker.start();
  return slaTicker;
}
