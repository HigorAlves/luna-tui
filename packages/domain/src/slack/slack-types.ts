/** One message of `conversations.history` / `conversations.replies`. */
export interface RawMessage {
  ts: string;
  user: string | null;
  botId: string | null;
  text: string;
  subtype: string | null;
  threadTs: string | null;
  replyCount: number;
  /** The ts of the latest reply, when Slack says. */
  latestReply: string | null;
  /** Files shared with the message, as references: never content, never an address the machine opens. */
  files?: { id: string; name: string; kind: string }[];
  /** The ts of the latest edit; null or absent when never edited. */
  editedTs?: string | null;
}

/** Names a user id; undefined keeps the id. */
export type NameResolver = (userId: string) => string | undefined;

export type TicketMark = { kind: "jira" | "github"; key: string };

export interface ShortlistEntry {
  slot: number;
  id: string;
  kind: "open" | "closed" | "backlog";
  /** Where a ticket-sourced card came from; null for a card the channel could see anyway. The board says so before the tap. */
  otherSource: TicketMark | null;
  /** Flattened, masked and capped: what the board shows for the slot. */
  title: string;
}
