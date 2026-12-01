// What the inbox keeps: a person's marks on items, the open conditions, the notices, and when the digest was last seen. No title and no text of anything.
import type { Notice } from "@hardness/contracts";

import type { InboxMark } from "../domain/inbox.ts";
import type { InboxSource, NewNotice, Open } from "../domain/inbox-notices.ts";

export interface InboxStore {
  marks(): Promise<Map<string, InboxMark>>;
  /** Writes when the stored rev is `ifRev` (0: none is stored); null otherwise. */
  mark(key: string, mark: Omit<InboxMark, "rev">, ifRev: number): Promise<InboxMark | null>;
  conditions(): Promise<Open>;
  /** The sources that were read once while notices were being made: what a source holds at its first reading is where it starts from. */
  baseline(): Promise<Set<InboxSource>>;
  /** One transaction. A notice already made for its kind, reference and episode is not made again. Each batch is later than every notice before it, so a
   *  cursor never passes one. Answers how many were made. */
  settle(change: { entered: ReadonlyArray<{ id: string; at: Date }>; left: readonly string[]; notices: readonly NewNotice[]; at: Date; baseline?: readonly InboxSource[] }): Promise<number>;
  /** After the cursor, by time and id. With no id it is everything after that time. */
  notices(after: NoticeCursor | null, limit: number): Promise<Notice[]>;
  /** Answers how many were not seen before. */
  noticesSeen(ids: readonly string[], at: Date): Promise<number>;
  digestSeenAt(): Promise<Date | null>;
  /** Never moves back. */
  digestSeen(at: Date): Promise<void>;
  prune(now: Date): Promise<void>;
}

export interface NoticeCursor {
  at: Date;
  id: string | null;
}

/** A notice and a mark on something that is gone live this long. */
export const NOTICE_DAYS = 30;
export const MARK_DAYS = 90;
