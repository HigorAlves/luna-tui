// The fields set with a transition, against the screen it opens: each value in the shape Jira takes for the field's type, and
// what is wrong with it said before anything is sent. A rich text stays markdown here (`{ markdown }`); the adapter makes it ADF. Pure.
import type { JiraField } from "@hardness/application/jira";

export interface ScreenFields {
  values: Record<string, unknown>;
  /** By field id, in words a person can act on. Empty: the values can be sent. */
  problems: Record<string, string>;
}

const empty = (value: unknown): boolean => value === undefined || value === null || value === "" || (Array.isArray(value) && value.length === 0);

/** `offScreen: "pass"` sends a field the screen does not list as it is (a declared one of luna.yaml), instead of refusing it. */
export function screenFields(screen: readonly JiraField[], input: Record<string, unknown>, options: { offScreen?: "refuse" | "pass" } = {}): ScreenFields {
  const out: ScreenFields = { values: {}, problems: {} };
  for (const [id, value] of Object.entries(input)) {
    const field = screen.find((f) => f.id === id);
    if (!field) {
      if (options.offScreen === "pass") out.values[id] = value;
      else out.problems[id] = `${id.slice(0, 100)} is not on the transition's screen`;
      continue;
    }
    if (value === undefined || value === "") continue;
    const read = value === null ? { value: null } : valueOf(field, value);
    if ("problem" in read) out.problems[id] = read.problem;
    else out.values[id] = read.value;
  }
  for (const field of screen) if (field.required && !field.hasDefault && !(field.id in out.problems) && empty(out.values[field.id])) out.problems[field.id] = `${field.name} is required`;
  return out;
}

type Read = { value: unknown } | { problem: string };

function valueOf(field: JiraField, value: unknown): Read {
  if (field.type !== "array") return one(field, field.type, value);
  const items: unknown[] = [];
  for (const item of Array.isArray(value) ? value : [value]) {
    const read = one(field, field.items ?? "string", item);
    if ("problem" in read) return read;
    items.push(read.value);
  }
  return { value: items };
}

function one(field: JiraField, type: string, value: unknown): Read {
  if (field.allowed && field.allowed.length > 0) {
    const wanted = named(value);
    const found = wanted === null ? undefined : (field.allowed.find((a) => a.id === wanted) ?? field.allowed.find((a) => a.name.toLowerCase() === wanted.toLowerCase()));
    if (found) return { value: found.id ? { id: found.id } : { name: found.name } };
    return { problem: `${field.name} takes one of: ${field.allowed.slice(0, 20).map((a) => a.name).join(", ")}` };
  }
  if (type === "number") {
    const n = typeof value === "string" && value.trim() === "" ? NaN : Number(value);
    return Number.isFinite(n) ? { value: n } : { problem: `${field.name} takes a number` };
  }
  // A value in Jira's own shape is the caller's.
  if (typeof value === "object") return { value };
  const text = String(value);
  if (type === "user") return { value: { accountId: text } };
  if (type === "option") return { value: { value: text } };
  if (type === "priority" || type === "resolution" || type === "version" || type === "component" || type === "issuetype" || type === "group") return { value: { name: text } };
  if (field.custom?.endsWith(":textarea") || field.id === "description" || field.id === "environment") return { value: { markdown: text } };
  return { value: text };
}

/** A value as a person or Jira names it: a string, or an object's id, name or value. */
function named(value: unknown): string | null {
  if (typeof value === "string" || typeof value === "number") return String(value);
  if (value && typeof value === "object") {
    const v = value as Record<string, unknown>;
    for (const key of ["id", "name", "value"]) if (typeof v[key] === "string" || typeof v[key] === "number") return String(v[key]);
  }
  return null;
}
