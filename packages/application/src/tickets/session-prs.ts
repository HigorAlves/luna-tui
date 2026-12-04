// The pull requests of tickets a session holds: each open one is read from GitHub on an interval, and a merge the backend saw closes its ticket.
import { GITHUB_HOST, parseRepo } from "@hardness/domain/github";
import { type GitHub, GitHubError } from "@application/shared/github.ts";
import type { TaskRow } from "@hardness/domain/tasks";
import type { Sessions } from "./sessions.ts";

/** What GitHub says of one pull request; `repo` is `host/owner/name`. */
export interface SessionPrFacts {
  state: "open" | "merged" | "closed";
  /** The head branch, and the `owner/name` it is in (null: deleted). */
  head: string | null;
  headRepo: string | null;
}

export interface SessionPrReader {
  /** All of it, for a pull request a session names; null when there is none. */
  facts(repo: string, number: number): Promise<SessionPrFacts | null>;
  state(repo: string, number: number): Promise<"open" | "merged" | "closed">;
}

/** Read as the repository's account. A host that is not GitHub is refused, and its ticket waits. */
export const sessionPrReader = (github: Pick<GitHub, "prMerged" | "prFacts" | "defaultBranch">): SessionPrReader => ({
  async facts(repo, number) {
    const at = parseRepo(repo);
    if (at?.host !== GITHUB_HOST) return null;
    // GraphQL says a pull request that is not there as an error.
    const node = await github.prFacts(at.slug, number).catch((error: unknown) => {
      if (error instanceof GitHubError && error.graphqlType === "NOT_FOUND") return null;
      throw error;
    });
    if (!node) return null;
    const { merged, state } = await github.prMerged(at.slug, number);
    return { state: merged ? "merged" : state, head: node.headRefName, headRepo: node.headRepository?.nameWithOwner ?? null };
  },
  /** A merge ends the ticket only into the repository's default branch: one into another branch (a stack, a release branch) is not the work landing, and
   *  says closed. A default branch that cannot be read says nothing: the ticket waits. */
  async state(repo, number) {
    const at = parseRepo(repo);
    if (at?.host !== GITHUB_HOST) throw new Error(`${repo} is not on ${GITHUB_HOST}`);
    const { merged, state } = await github.prMerged(at.slug, number);
    if (!merged) return state;
    const [node, base] = await Promise.all([github.prFacts(at.slug, number), github.defaultBranch(at.slug)]);
    if (!node || !base) throw new Error(`${repo}#${number} merged, but ${node ? "the default branch" : "what it merged into"} could not be read: whether it ends the ticket is not known`);
    return node.baseRefName.toLowerCase() === base.toLowerCase() ? "merged" : "closed";
  },
});

export interface SessionPrsOptions {
  reader: Pick<SessionPrReader, "state">;
  /** The tickets a session holds. */
  held(): Promise<TaskRow[]>;
  sessions: Pick<Sessions, "prRead">;
  changed?: (taskId: string) => Promise<void>;
  intervalMs: number;
  warn?: (message: string) => void;
}

export class SessionPrs {
  private timer: NodeJS.Timeout | undefined;
  private running: Promise<void> | null = null;

  constructor(private readonly options: SessionPrsOptions) {}

  start(): void {
    if (this.timer) return;
    this.timer = setInterval(() => void this.tick(), this.options.intervalMs);
    this.timer.unref();
  }

  stop(): void {
    clearInterval(this.timer);
    this.timer = undefined;
  }

  /** Resolves once no pass is under way. */
  async settled(): Promise<void> {
    await this.running;
  }

  /** One pass; a pass already running is shared. A read that fails leaves its ticket as it is, and the others go on. */
  tick(): Promise<void> {
    this.running ??= this.pass().finally(() => {
      this.running = null;
    });
    return this.running;
  }

  private async pass(): Promise<void> {
    const warn = this.options.warn ?? ((message: string) => console.warn(message));
    for (const task of await this.options.held().catch(() => [] as TaskRow[])) {
      const pr = task.session?.pr;
      if (!pr || pr.state === "merged") continue;
      try {
        const state = await this.options.reader.state(pr.repo, pr.number);
        if (state === pr.state) continue;
        await this.options.sessions.prRead(task.id, { repo: pr.repo, number: pr.number, state });
        await this.options.changed?.(task.id);
      } catch (error) {
        warn(`session pull request ${pr.repo}#${pr.number}: ${error instanceof Error ? error.message : String(error)}`);
      }
    }
  }
}
