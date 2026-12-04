// Where Slack text is, and what is left of a value without it: for a trace, ids and lengths; for a row past its 30 days, its shape. Pure.
import type { TaskRow } from "@domain/tasks/task.ts";

/** What replaces a text that was cleared. */
export const CLEARED = "[cleared]";

type CardLike = { sources?: unknown; audience?: unknown; links?: unknown } | null | undefined;
const kindOf = (value: unknown): unknown => (value !== null && typeof value === "object" ? (value as { kind?: unknown }).kind : undefined);
const fromSlack = (list: unknown): boolean => Array.isArray(list) && list.some((entry) => kindOf(entry) === "slack");

/** A card whose own text came from Slack: its source, a report merged into it, the origin it was split from, or, for a ticket made from a Slack item
 *  by the new contract (source `luna`), the thread in its links. A card a thread was only attached to holds none of the thread's text. */
export function namesSlack(task: Pick<TaskRow, "source" | "card">): boolean {
  const card = task.card as CardLike;
  if (kindOf(task.source) === "slack" || fromSlack(card?.sources) || fromSlack(card?.audience)) return true;
  return kindOf(task.source) === "luna" && Object.keys((card?.links as object | undefined) ?? {}).some((key) => key.startsWith("slack:"));
}

/** A pack's context with Slack text in it: a conversation, a batch of messages, or a part that says it is from Slack (a questionnaire, an incident's signal). */
export function contextHoldsSlack(context: object): boolean {
  return "conversation" in context || "slack" in context || "chat" in context || saysSlack(context);
}

function saysSlack(value: unknown): boolean {
  if (Array.isArray(value)) return value.some(saysSlack);
  if (value === null || typeof value !== "object") return false;
  const { source, kind } = value as { source?: unknown; kind?: unknown };
  return source === "slack" || kind === "slack" || Object.values(value).some(saysSlack);
}

/** The keys whose value is an id, an enum or a state when it looks like one. */
const WORDS = new Set([
  "id", "kind", "type", "by", "from", "to", "event", "stage", "status", "state", "outcome", "gate", "engine", "pack", "model", "modelId", "runtime", "verdict", "overall", "severity", "level", "priority", "choice", "profile", "relation", "size", "archiveReason", "escalation", "reason", "container",
]);
/** A `reason` is kept only when it is one of the machine's own (`over_budget`): one plain word could be somebody's. */
const REASON = /^[a-z0-9]+(?:_[a-z0-9]+)+$/;
/** One machine word: no space, no capital in the middle of a sentence to read. */
const WORD = /^[a-z0-9_]{1,40}$/;
/** An id the machine or Slack gives: it has a digit and no space. */
const ID = /^(?=.*\d)[A-Za-z0-9_.:@/-]{1,120}$/;
const ID_KEYS = new Set(["id", "engine", "model", "modelId", "container"]);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SHA = /^(?=.*\d)[0-9a-f]{7,64}$/;
const TIME = /^\d{4}-\d{2}-\d{2}(T[\d:.]+(Z|[+-]\d{2}:?\d{2})?)?$/;
const PR_URL = /^https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/(?:pull|issues)\/\d+$/;

/** A string that is no text, whoever wrote it. */
function plain(value: string, key: string | undefined): boolean {
  if (UUID.test(value) || SHA.test(value) || TIME.test(value) || PR_URL.test(value)) return true;
  if (key === undefined) return false;
  if (key === "reason") return REASON.test(value);
  return (WORDS.has(key) && WORD.test(value)) || (ID_KEYS.has(key) && ID.test(value));
}

function walk(value: unknown, replace: (text: string) => unknown, key?: string): unknown {
  if (typeof value === "string") return value === "" || value === CLEARED || plain(value, key) ? value : replace(value);
  if (Array.isArray(value)) return value.map((entry) => walk(entry, replace));
  if (value !== null && typeof value === "object") return Object.fromEntries(Object.entries(value).map(([k, entry]) => [k, walk(entry, replace, k)]));
  return value;
}

/** A value as a trace may carry it: ids, enums, numbers, and how long each text was. */
export const textLengths = (value: unknown): unknown => walk(value, (text) => ({ chars: text.length }));

/** A value with every text in it cleared; a string stays a string, so whoever reads the row finds its shape. */
export const clearedText = <T>(value: T): T => walk(value, () => CLEARED) as T;
