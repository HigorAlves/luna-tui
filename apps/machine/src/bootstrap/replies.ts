// What the thread replies may do by themselves now: a comment on an issue under `settings/tickets`, a Slack message under `settings/slack`. A person's
// tap asks neither. And the machine's own Slack thread, with the bot token of the credential in use.
import { boundFetch } from "../adapters/settings/bound-fetch.ts";
import type { SlackOptions } from "../application/threads.ts";
import { SLACK_HOST } from "../domain/credential-host.ts";
import type { Machine } from "./machine.ts";

export const repliesAllowed = (m: Pick<Machine, "settings">) => (where: "issue" | "slack"): boolean => m.settings.enabled(where === "issue" ? "tickets" : "slack");

/** The bot's thread: its channel is the environment's (`MACHINE_SLACK_CHANNEL`). */
export function botThread(m: Pick<Machine, "config" | "live" | "seams">): SlackOptions | undefined {
  const channel = m.config.slack?.channel;
  const token = m.live.botToken();
  return channel && token ? { token, channel, fetch: boundFetch({ hosts: [SLACK_HOST], redirects: "answer", ...m.seams }) } : undefined;
}
