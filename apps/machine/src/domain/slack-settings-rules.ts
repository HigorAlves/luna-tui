// The rules of one workspace, from the `slack` settings area: what the rules of all say, with the workspace's lists added and its single
// values in their place. And the other way round once: the old hand-edited slack-triage.md as a part of the settings.
import { DEFAULT_SLACK_SETTINGS, type SlackPriority, type SlackSettings, type SlackSettingsPatch } from "@hardness/contracts";

import { type LearnedPrior, type QuietHours, type SlackRules, type SlaTargets } from "./slack-rules.ts";

export interface WorkspaceRules extends SlackRules {
  /** Done also moves the read cursor in Slack. */
  markRead: boolean;
  scope: "opted_in" | "all";
}

const PRIORITIES: SlackPriority[] = ["P0", "P1", "P2", "P3"];
const name = (value: string): string => value.trim().replace(/^[@#]/, "").toLowerCase();
const names = (...lists: Array<string[] | undefined>): string[] => [...new Set(lists.flatMap((l) => l ?? []).map(name).filter(Boolean))];
const minutes = (clock: string): number => Number(clock.slice(0, 2)) * 60 + Number(clock.slice(3, 5));
const clock = (total: number): string => `${String(Math.floor(total / 60)).padStart(2, "0")}:${String(total % 60).padStart(2, "0")}`;
const quietOf = (q: { start: string; end: string } | null): QuietHours | null => (q ? { start: minutes(q.start), end: minutes(q.end) } : null);

export function rulesOf(settings: SlackSettings, workspace: string, learned: Record<string, LearnedPrior> = {}): WorkspaceRules {
  const over = settings.workspaces[workspace] ?? {};
  const clocks = { ...DEFAULT_SLACK_SETTINGS.replyClocks, ...settings.replyClocks, ...over.replyClocks };
  return {
    vips: names(settings.vips, over.vips),
    muted: names(settings.muted, over.muted),
    p0Keywords: [...new Set([...settings.p0Keywords, ...(over.p0Keywords ?? [])].map((w) => w.trim().toLowerCase()).filter(Boolean))],
    quietHours: quietOf(over.quietHours === undefined ? settings.quietHours : over.quietHours),
    notes: over.notes ?? settings.notes,
    learned,
    sla: Object.fromEntries(PRIORITIES.map((p) => [p, clocks[p] ?? null])) as SlaTargets,
    markRead: over.markRead ?? settings.markRead,
    scope: over.scope ?? settings.scope,
  };
}

const fits = (value: string): boolean => value.length > 0 && value.length <= 120;

/** The old rules as a part of the settings. What the settings would refuse is left out, so one odd line never loses the rest. */
export function settingsOfRules(rules: SlackRules): SlackSettingsPatch {
  const q = rules.quietHours;
  const inDay = (m: number) => m >= 0 && m < 24 * 60;
  const quiet = q && inDay(q.start) && inDay(q.end) ? { start: clock(q.start), end: clock(q.end) } : null;
  const usable = (seconds: number | null) => seconds === null || (Number.isInteger(seconds) && seconds >= 1 && seconds <= 30 * 86_400);
  return {
    vips: rules.vips.filter(fits).slice(0, 200),
    muted: rules.muted.filter(fits).slice(0, 200),
    p0Keywords: rules.p0Keywords.filter(fits).slice(0, 200),
    quietHours: quiet,
    replyClocks: Object.fromEntries(PRIORITIES.filter((p) => usable(rules.sla[p])).map((p) => [p, rules.sla[p]])),
    notes: rules.notes.slice(0, 4000),
  };
}
