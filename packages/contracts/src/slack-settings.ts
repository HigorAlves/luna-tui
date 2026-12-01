// `values` of the `slack` settings area (`GET|PATCH /settings/slack`, RFC 0014): the rules that were the hand-edited slack-triage.md,
// and the names of the workspaces and channels the machine sends to by itself. No secret and no host is here.
import { z } from "zod";

import { SlackPriority } from "./slack.ts";

const Team = z.string().regex(/^[TE][A-Z0-9]+$/, "a Slack team id");
const Channel = z.string().regex(/^[CDG][A-Z0-9]+$/, "a Slack channel id");
/** `HH:MM`, the machine's local time. */
const Clock = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/, "HH:MM");
/** A handle, a name or an id, as a person writes it: with or without `@` or `#`. */
const Name = z.string().trim().min(1).max(120);
const Names = z.array(Name).max(200);

/** Seconds a person gives themselves to reply, by priority; null when that priority has no clock. */
const ReplyClocks = z.partialRecord(SlackPriority, z.number().int().min(1).max(30 * 86_400).nullable());
const QuietHours = z.object({ start: Clock, end: Clock }).strict();

/** What one workspace may set over the rules of all of them: a list adds, anything else takes the place. A key left out says nothing; null in `quietHours` is "none here". */
export const SlackRulesOverride = z
  .object({
    vips: Names.optional(),
    muted: Names.optional(),
    p0Keywords: Names.optional(),
    quietHours: QuietHours.nullable().optional(),
    replyClocks: ReplyClocks.optional(),
    notes: z.string().max(4000).optional(),
    markRead: z.boolean().optional(),
    scope: z.enum(["opted_in", "all"]).optional(),
  })
  .strict();
export type SlackRulesOverride = z.infer<typeof SlackRulesOverride>;

export const SlackSettings = z
  .object({
    /** People whose messages are at least P1. */
    vips: Names.default([]),
    /** Channels that are never stored. */
    muted: Names.default([]),
    /** A message with one of these is P0. */
    p0Keywords: Names.default(["incident", "outage"]),
    /** Only P0 raises a notice inside it; null for none. */
    quietHours: QuietHours.nullable().default(null),
    replyClocks: ReplyClocks.default({ P0: 600, P1: 1800, P2: 3600, P3: 3600 }),
    /** Free text the triage model reads. */
    notes: z.string().max(4000).default(""),
    /** Done also moves the read cursor in Slack. */
    markRead: z.boolean().default(false),
    /** `opted_in` reads the watched and claimed channels; `all` also mentions and every DM. */
    scope: z.enum(["opted_in", "all"]).default("opted_in"),
    intervalSeconds: z.number().int().min(10).max(3600).default(60),
    /** Per workspace, by team id. */
    workspaces: z.record(Team, SlackRulesOverride).default({}),
    /** The workspace that the bare channel ids of `luna.yaml` mean; needed only with several configured. */
    channelsWorkspace: Team.nullable().default(null),
    /** The daily digest of one workspace, sent in that workspace: to the person's own DM with no channel. */
    digest: z.object({ workspace: Team, channel: Channel.nullable().default(null), at: Clock }).strict().nullable().default(null),
    /** Where the approved status report's summary goes. */
    statusReport: z.object({ workspace: Team, channel: Channel }).strict().nullable().default(null),
    /** The channel incidents are read from. */
    incidents: z.object({ workspace: Team, channel: Channel }).strict().nullable().default(null),
    /** The channel the bot opens a thread per ticket in (`conversation.auto: on`). */
    bot: z.object({ workspace: Team, channel: Channel }).strict().nullable().default(null),
    /** Set once the old rules file was read into this area; the file is never read again. Written by the machine alone. */
    imported: z.object({ at: z.string(), found: z.boolean(), /** The workspace that was configured then: it took the learned lines and the sends of the environment. Null until it answered who it is. */ workspace: Team.nullable().default(null) }).strict().nullable().default(null),
  })
  .strict();
export type SlackSettings = z.infer<typeof SlackSettings>;

/** A part of the values: a key given replaces what was there, except `workspaces`, which is merged by team id (null takes one out). `imported` is the machine's. */
export const SlackSettingsPatch = z
  .object({
    vips: Names,
    muted: Names,
    p0Keywords: Names,
    quietHours: QuietHours.nullable(),
    replyClocks: ReplyClocks,
    notes: z.string().max(4000),
    markRead: z.boolean(),
    scope: z.enum(["opted_in", "all"]),
    intervalSeconds: z.number().int().min(10).max(3600),
    workspaces: z.record(Team, SlackRulesOverride.nullable()),
    channelsWorkspace: Team.nullable(),
    digest: SlackSettings.shape.digest.unwrap(),
    statusReport: SlackSettings.shape.statusReport.unwrap(),
    incidents: SlackSettings.shape.incidents.unwrap(),
    bot: SlackSettings.shape.bot.unwrap(),
  })
  .partial()
  .strict();
export type SlackSettingsPatch = z.infer<typeof SlackSettingsPatch>;

export const DEFAULT_SLACK_SETTINGS: SlackSettings = SlackSettings.parse({});

/** The values with a part laid over them. Throws a ZodError on a part that does not fit. */
export function patchSlackSettings(current: SlackSettings, part: unknown): SlackSettings {
  const { workspaces, replyClocks, ...rest } = SlackSettingsPatch.parse(part);
  const given = Object.fromEntries(Object.entries(rest).filter(([, value]) => value !== undefined));
  const merged: Record<string, unknown> = { ...current.workspaces };
  for (const [team, over] of Object.entries(workspaces ?? {})) {
    if (over === null) delete merged[team];
    else merged[team] = over;
  }
  return SlackSettings.parse({ ...current, ...given, ...(replyClocks ? { replyClocks: { ...current.replyClocks, ...replyClocks } } : {}), workspaces: merged });
}
