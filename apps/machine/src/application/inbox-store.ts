// What the inbox keeps: a person's marks on items, the open conditions, the notices, and when the digest was last seen. No title and no text of anything.
import type { Notice } from "@hardness/contracts";

import type { InboxMark } from "../domain/inbox.ts";
import type { NewNotice, Open } from "../domain/inbox-notices.ts";

export interface InboxStore {
  marks(): Promise<Map<string, InboxMark>>;
  /** Writes when the stored rev is `ifRev` (0: none is stored); null otherwise. */
  mark(key: string, mark: Omit<InboxMark, "rev">, ifRev: number): Promise<InboxMark | null>;
  conditions(): Promise<Open>;
  /** One transaction. A notice already made for its kind, reference and episode is not made again. Answers how many were. */
  settle(change: { entered: ReadonlyArray<{ id: string; at: Date }>; left: readonly string[]; notices: readonly NewNotice[]; at: Date }): Promise<number>;
  /** Made after `since`, oldest first. */
  notices(since: Date | null, limit: number): Promise<Notice[]>;
  /** Answers how many were not seen before. */
  noticesSeen(ids: readonly string[], at: Date): Promise<number>;
  digestSeenAt(): Promise<Date | null>;
  /** Never moves back. */
  digestSeen(at: Date): Promise<void>;
  prune(now: Date): Promise<void>;
}

/** A notice and a mark on something that is gone live this long. */
export const NOTICE_DAYS = 30;
export const MARK_DAYS = 90;
