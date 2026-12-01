// What the thread replies may do by themselves now: a comment on an issue under `settings/tickets`, a Slack message under `settings/slack`. A person's
// tap asks neither.
import type { Machine } from "./machine.ts";

export const repliesAllowed = (m: Pick<Machine, "settings">) => (where: "issue" | "slack"): boolean => m.settings.enabled(where === "issue" ? "tickets" : "slack");
