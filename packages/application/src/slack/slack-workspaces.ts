// What the machine keeps of each Slack workspace by itself: who it is, where its reads got to and what it learned. Each workspace resumes
// from its own cursor after a restart, so one that failed for a while skips nothing because another went on. Postgres implements it in
// packages/adapters/src/persistence/slack/slack-workspaces.ts; tests use `MemorySlackWorkspaces` (test/slack.ts).
import type { LearnedPrior } from "@hardness/domain/slack";

/** Who a credential belongs to, from `auth.test`. */
export interface SlackIdentity {
  teamId: string;
  teamName: string;
  /** The workspace's own address, `https://acme.slack.com/`; null when Slack did not say. */
  url: string | null;
  userId: string;
  userName: string;
}

/** Where a workspace's reads got to. */
export interface SlackCursors {
  /** The newest mention read through search. */
  sinceTs: string | null;
  /** When the last whole read began: nothing older than this was missed. */
  readToTs: string | null;
  /** The newest message read, per channel id. */
  channels: Record<string, string>;
  polledAt: Date | null;
}

export interface SlackWorkspaceState extends SlackCursors {
  id: string;
  name: string;
  url: string | null;
  userId: string;
  userName: string;
  /** The credential that read it last. */
  credential: string;
  /** Where its very first read starts; never moved, so a workspace that fails from the first poll skips nothing. */
  startedTs: string;
  /** Set while no credential reads it: its text is cleared 30 days after. */
  removedAt: Date | null;
}

export interface SlackWorkspaceStore {
  all(): Promise<SlackWorkspaceState[]>;
  get(id: string): Promise<SlackWorkspaceState | null>;
  /** The workspace as its credential answers now; the first time, its reads start at `startedTs`. Clears `removedAt`. */
  known(identity: SlackIdentity, credential: string, startedTs: string): Promise<SlackWorkspaceState>;
  saveCursors(id: string, cursors: SlackCursors): Promise<void>;
  /** No credential reads it any more; the first time it is said is kept. */
  remove(id: string, at: Date): Promise<void>;
  /** True for the one call of the day that may post this workspace's digest. */
  claimDigest(id: string, day: string): Promise<boolean>;
  /** Gives the rows from before several workspaces to this one. `everything`: it is the one that was configured, so also the rows that hold
   *  no address, and the watches; a row whose address is another workspace's is never taken. Answers how many items moved. */
  adopt(identity: SlackIdentity, options: { everything: boolean }): Promise<number>;

  learned(workspace: string): Promise<Record<string, LearnedPrior>>;
  learn(workspace: string, key: string, direction: LearnedPrior["direction"], label?: string): Promise<void>;
  /** The lines of the old learned file; a key that is there already stays as it is. */
  importLearned(workspace: string, priors: Record<string, LearnedPrior>): Promise<void>;
  /** Takes one back (an undone Done). */
  unlearn(workspace: string, key: string, direction: LearnedPrior["direction"]): Promise<void>;
}
