// The planner's calendar: civil days (`yyyy-MM-dd`) in the client's time zone, when a recurrence falls, and what rolls over when the day turns. Pure.
// A day is counted as a day of the calendar, never as 24 hours, so a change of the clocks moves nothing.
import { createHash } from "node:crypto";

import type { PlanFields, PlannerSettings, RecurrenceRule } from "@hardness/contracts";

const DAY_MS = 86_400_000;
const utc = (day: string): number => Date.parse(`${day}T00:00:00Z`);

/** The day it is in `timeZone` at `at`. */
export function todayIn(timeZone: string, at: Date): string {
  const parts = new Intl.DateTimeFormat("en-CA", { timeZone, calendar: "gregory", numberingSystem: "latn", year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(at);
  const part = (type: string) => parts.find((p) => p.type === type)!.value;
  return `${part("year").padStart(4, "0")}-${part("month")}-${part("day")}`;
}

export const addDays = (day: string, days: number): string => new Date(utc(day) + days * DAY_MS).toISOString().slice(0, 10);
export const daysBetween = (from: string, to: string): number => Math.round((utc(to) - utc(from)) / DAY_MS);
/** 1 is Sunday, 7 is Saturday, as a recurrence's rule counts them. */
export const weekdayOf = (day: string): number => new Date(utc(day)).getUTCDay() + 1;

/** The first instant at which it is `day` in `timeZone`: the local midnight, or the first moment after it where the clocks skip it. */
export function startOfDay(timeZone: string, day: string): Date {
  // The zone is at most 14 hours from UTC, so the day begins inside this window; whole minutes, as no zone today changes off one.
  let low = Math.floor((utc(day) - 15 * 3_600_000) / 60_000);
  let high = Math.floor((utc(day) + 15 * 3_600_000) / 60_000);
  while (high - low > 1) {
    const middle = Math.floor((low + high) / 2);
    if (todayIn(timeZone, new Date(middle * 60_000)) < day) low = middle;
    else high = middle;
  }
  return new Date(high * 60_000);
}

/** How long until the day turns in `timeZone`. */
export const msToNextDay = (timeZone: string, at: Date): number => startOfDay(timeZone, addDays(todayIn(timeZone, at), 1)).getTime() - at.getTime();

/** When the calendar month `at` is in began in `timeZone`: a project's budget counts from there. */
export const monthStartIn = (timeZone: string, at: Date): Date => startOfDay(timeZone, `${todayIn(timeZone, at).slice(0, 7)}-01`);

export interface Recurrence {
  id: string;
  rule: RecurrenceRule;
  startDay: string;
  stoppedAfter: string | null;
}

export function fallsOn(r: Recurrence, day: string): boolean {
  if (day < r.startDay || (r.stoppedAfter !== null && day > r.stoppedAfter)) return false;
  const weekday = weekdayOf(day);
  switch (r.rule.kind) {
    case "daily":
      return true;
    case "weekdays":
      return weekday >= 2 && weekday <= 6;
    case "weekly":
      return r.rule.days.includes(weekday);
    case "everyNDays":
      return daysBetween(r.startDay, day) % r.rule.n === 0;
    case "monthly": {
      const [year, month, dom] = day.split("-").map(Number) as [number, number, number];
      return dom === Math.min(r.rule.day, new Date(Date.UTC(year, month, 0)).getUTCDate());
    }
  }
}

/** One id for a recurrence on a day, whoever makes the copy (the notch's `BoardLogic.taskId`): made twice, it is one ticket. */
export function occurrenceId(recurrenceId: string, day: string): string {
  const bytes = createHash("sha256").update(`${recurrenceId.toUpperCase()}|${day}`).digest().subarray(0, 16);
  bytes[6] = (bytes[6]! & 0x0f) | 0x50;
  bytes[8] = (bytes[8]! & 0x3f) | 0x80;
  const hex = bytes.toString("hex");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

/** How far ahead the copies are made: today and tomorrow. */
export const RECUR_AHEAD_DAYS = 1;

/** The copies still to make, today and the days ahead. `taken` are the ids of tickets that are, or were. */
export function dueOccurrences<R extends Recurrence>(recurrences: readonly R[], today: string, taken: ReadonlySet<string>): Array<{ recurrence: R; day: string; id: string }> {
  const due: Array<{ recurrence: R; day: string; id: string }> = [];
  for (const recurrence of recurrences) {
    for (let ahead = 0; ahead <= RECUR_AHEAD_DAYS; ahead++) {
      const day = addDays(today, ahead);
      const id = occurrenceId(recurrence.id, day);
      if (fallsOn(recurrence, day) && !taken.has(id)) due.push({ recurrence, day, id });
    }
  }
  return due;
}

export type RollTicket = { id: string; ended: boolean } & Pick<PlanFields, "day" | "dayOrder" | "order" | "recurrenceId" | "rolledCount">;
export interface Rolled {
  id: string;
  day: string;
  dayOrder: number;
  startMinute: null;
  rolledCount: number;
  lastRoll: { from: string; onto: string };
}

/** What the day's turn moves onto `today`: open tickets of an earlier day, not later than the limit, recurring ones only when asked. */
export function rollover(tickets: readonly RollTicket[], today: string, settings: Pick<PlannerSettings, "rollover" | "rollToTop" | "rollRecurring" | "rollLimitDays">): Rolled[] {
  if (!settings.rollover) return [];
  const late = tickets.filter((t) => !t.ended && t.day !== null && t.day < today && (t.recurrenceId === null || settings.rollRecurring) && daysBetween(t.day, today) <= settings.rollLimitDays);
  if (late.length === 0) return [];
  const places = tickets.filter((t) => !t.ended && t.day === today).map((t) => t.dayOrder ?? t.order ?? 0);
  const first = places.length > 0 ? Math.min(...places) : 1;
  let edge = settings.rollToTop ? first - 1 : Math.max(0, ...places) + 1;
  return late
    .sort((a, b) => (a.day! < b.day! ? -1 : a.day! > b.day! ? 1 : (a.order ?? 0) - (b.order ?? 0)))
    .map((t) => {
      const dayOrder = edge;
      edge += settings.rollToTop ? -1 : 1;
      return { id: t.id, day: today, dayOrder, startMinute: null, rolledCount: t.rolledCount + 1, lastRoll: { from: t.day!, onto: today } };
    });
}
