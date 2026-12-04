// The id of a Slack item, with its workspace in it: `<team>:<channel>:<root ts>`, so the same channel and message on two workspaces are
// two items. An old-form id (`<channel>:<root ts>`, from before several workspaces) names no workspace. A reaction's id ends in `:reaction`.

export interface SlackRef {
  /** The team id; null for an old-form id. */
  workspace: string | null;
  channel: string;
  /** The ts of the thread's first message. */
  root: string;
}

const PART = /^[A-Za-z0-9._-]+$/;
const REACTION = "reaction";

/** The parts of an item id; null for a string that is none. */
export function slackRef(id: string): SlackRef | null {
  const parts = id.split(":");
  if (parts.length > 2 && parts.at(-1) === REACTION) parts.pop();
  if (parts.length < 2 || parts.length > 3 || !parts.every((p) => PART.test(p))) return null;
  const [root, channel, workspace] = parts.reverse();
  return { workspace: workspace ?? null, channel: channel!, root: root! };
}

export const slackItemId = (workspace: string | null | undefined, channel: string, root: string, kind?: "reaction"): string =>
  [...(workspace ? [workspace] : []), channel, root, ...(kind ? [kind] : [])].join(":");

/** The thread's root ts of an item id; `fallback` when the string is no id. */
export const rootTsOf = (id: string, fallback = ""): string => slackRef(id)?.root ?? fallback;
