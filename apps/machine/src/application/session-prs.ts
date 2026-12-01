// The pull requests of tickets a session holds: each open one is read from GitHub on an interval, and a merge the backend saw closes its ticket.
import { GITHUB_HOST, parseRepo } from "../domain/github-routing.ts";
import type { GitHub } from "./github.ts";
import type { TaskRow } from "../domain/task.ts";
import type { Sessions } from "./sessions.ts";

/** What GitHub says of one pull request; `repo` is `host/owner/name`. */
export interface SessionPrReader {
  state(repo: string, number: number): Promise<"open" | "merged" | "closed">;
}

/** Read as the repository's account. A host that is not GitHub is refused, and its ticket waits. */
export const sessionPrReader = (github: Pick<GitHub, "prMerged">): SessionPrReader => ({
  async state(repo, number) {
    const at = parseRepo(repo);
    if (at?.host !== GITHUB_HOST) throw new Error(`${repo} is not on ${GITHUB_HOST}`);
    const { merged, state } = await github.prMerged(at.slug, number);
    return merged ? "merged" : state;
  },
});

export interface SessionPrsOptions {
  reader: SessionPrReader;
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
