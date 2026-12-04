// Jira's side of the link, mirrored onto the task every few minutes: status, priority, due date
// and issue type, so the board shows what Jira says without asking it, plus the site's timezone
// (read once from `/myself`), which says when a due date's day ends. Each site has its own pass:
// a refused token, a rate limit or an unreachable site ends that site's alone, and its tickets
// stay as last read. A refresh that shows nothing new is not written, so the task keeps its seq;
// one that was written is published. When the issue reaches a Done-category status (or Cancelled
// / Won't Do) while the task is still open, the task gets a `jira.moved` event: someone decided
// in Jira, and you decide what the ticket does. A link left blocked by JiraSync is tried again on
// each pass while the issue is reachable, through the `retryBlocked` hook (JiraSync.retry), which
// clears the mark when the move lands. It runs only while `settings/jira` is on, on a timer, and
// never throws. It also warns, once a day inside the last two weeks, that a site's token is about
// to go. No log line holds a word of Jira's.
import { JiraLink, isTerminal } from "@hardness/contracts";

import { canonicalTicketOf, markMine } from "@hardness/domain/tickets";
import { jiraOf } from "@hardness/domain/jira";
import { siteOfLink } from "@hardness/domain/shared";
import type { TaskRow } from "@hardness/domain/tasks";
import { Fence, type Pass, isFenced } from "@application/ops/fence.ts";
import { JiraAuthError, JiraError, JiraRateLimitError, jiraWhy } from "./jira.ts";
import type { JiraSite, JiraSites } from "./jira-sites.ts";
import { joinedPass } from "./joined-pass.ts";

export interface JiraWatchOptions {
  pipeline: {
    list(): Promise<TaskRow[]>;
    get(id: string): Promise<TaskRow>;
    record(id: string, kind: string, payload: Record<string, unknown>): Promise<void>;
    setJira(id: string, link: JiraLink | null): Promise<TaskRow>;
  };
  sites: JiraSites;
  intervalMs: number;
  /** Whether the loop may run now (`settings/jira.enabled`); asked before each issue. Absent, always. */
  enabled?: () => boolean;
  /** Told about a task whose link was written, so whose `seq` moved. */
  publish?: (task: TaskRow) => void;
  /** The ticket machine's events: each linked issue, as a canonical ticket, with its card. Never posts; a failure is a warning. */
  tickets?: { handle(ticket: import("@hardness/contracts").CanonicalTicket, task: TaskRow, pass?: Pass): Promise<unknown> };
  /** Tries the declared transition a blocked link still waits for; JiraSync.retry in the machine. */
  retryBlocked?: (task: TaskRow) => Promise<void>;
  now?: () => Date;
  warn?: (message: string) => void;
}

/** How soon the timer looks again at the earliest, however short a site's pause. */
const MIN_DELAY_MS = 5_000;
/** Warn this long before the token's configured expiry, once a day. */
export const EXPIRY_WARNING_MS = 14 * 86_400_000;
const DAY_MS = 86_400_000;

/** A status that ends the issue on Jira's side without the task closing. */
export function endedInJira(status: string | null, categoryKey: string | null): boolean {
  if (categoryKey === "done") return true;
  return /^(cancell?ed|won'?t do|wont do)$/i.test((status ?? "").trim());
}

export class JiraWatch {
  private timer: NodeJS.Timeout | undefined;
  private started = false;
  readonly fence = new Fence();
  /** The poll under way, with the pass it runs under; one that has ended is shared with nobody. */
  private polling: { pass: Pass; done: Promise<void> } | null = null;
  private readonly running = new Set<Promise<void>>();
  /** The sites whose refused token was warned about, and when each one's expiry last was. */
  private readonly warnedAuth = new Set<string>();
  private readonly lastExpiryWarning = new Map<string, number>();
  private readonly now: () => Date;
  private readonly warn: (message: string) => void;

  constructor(private readonly options: JiraWatchOptions) {
    this.now = options.now ?? (() => new Date());
    this.warn = options.warn ?? ((message) => console.warn(message));
  }

  /** How long until the next poll: the interval, or less when a site's pause ends before it. */
  get nextDelayMs(): number {
    const now = this.now().getTime();
    const ends = this.options.sites.list().flatMap((s) => (s.backoffUntil ? [s.backoffUntil.getTime() - now] : []));
    return Math.max(MIN_DELAY_MS, Math.min(this.options.intervalMs, ...ends));
  }

  /** Polls now, then again after each poll's delay. Never throws. May be called again after `stop`. */
  start(): void {
    if (this.started) return;
    this.started = true;
    this.fence.renew();
    const pass = this.fence.pass();
    const poll = () => {
      void this.pollOnce()
        .catch((error: unknown) => this.warn(`jira watch: poll failed: ${jiraWhy(error)}`))
        .finally(() => {
          if (pass.ended) return;
          this.timer = setTimeout(poll, this.nextDelayMs);
          this.timer.unref();
        });
    };
    poll();
  }

  /** Stops the timer and ends the poll under way: none of its later calls is made. */
  stop(): void {
    this.started = false;
    this.fence.renew();
    if (this.timer) clearTimeout(this.timer);
    this.timer = undefined;
  }

  /** Resolves once no poll is under way. */
  async settled(): Promise<void> {
    while (this.running.size > 0) await Promise.allSettled([...this.running]);
  }

  /** One pass over the open linked tasks of every site that may be asked; a pass already running is shared. */
  pollOnce(): Promise<void> {
    if (this.polling && !this.polling.pass.ended) return this.polling.done;
    const pass = joinedPass([this.fence.pass()], () => this.on());
    const done = this.poll(pass)
      .catch((error: unknown) => {
        if (!isFenced(error)) throw error;
      })
      .finally(() => {
        this.running.delete(done);
        if (this.polling?.done === done) this.polling = null;
      });
    this.polling = { pass, done };
    this.running.add(done);
    done.catch(() => {});
    return done;
  }

  private on(): boolean {
    return this.options.enabled?.() ?? true;
  }

  private async poll(pass: Pass): Promise<void> {
    if (pass.ended) return;
    const sites = this.options.sites.list();
    for (const site of sites) this.warnExpiry(site);
    const linked = (await pass.guard(this.options.pipeline).list()).filter((t) => !isTerminal(t.state) && jiraOf(t));
    // Side by side: a site that is slow to fail does not hold up the others, and one whose credential changes ends alone.
    await Promise.all(
      sites
        .filter((site) => site.ready())
        .map((site) =>
          this.pollSite(site, site.pass([pass]), linked.filter((t) => this.options.sites.forLink(jiraOf(t)!) === site)).catch((error: unknown) => {
            if (!isFenced(error)) this.warn(`jira watch: ${site.site}: ${jiraWhy(error)}`);
          }),
        ),
    );
  }

  private async pollSite(site: JiraSite, pass: Pass, tasks: TaskRow[]): Promise<void> {
    if (tasks.length === 0) return;
    let timeZone: string | null = null;
    try {
      timeZone = (await site.identity()).timeZone;
    } catch (error) {
      if (isFenced(error)) throw error;
      pass.check();
      if (this.ends(site, error)) return;
      this.warn(`jira watch: could not read the timezone of ${site.site}: ${jiraWhy(error)}`);
    }
    for (const task of tasks) {
      pass.check();
      try {
        await this.refresh(site, pass, task, timeZone);
        pass.check();
        this.warnedAuth.delete(site.site);
      } catch (error) {
        if (isFenced(error)) throw error;
        pass.check();
        if (this.ends(site, error)) return;
        this.warn(`jira watch: ${jiraOf(task)!.key} on ${site.site} (task ${task.id.slice(0, 8)}): ${jiraWhy(error)}`);
      }
    }
    site.polled();
  }

  private async refresh(site: JiraSite, pass: Pass, task: TaskRow, timeZone: string | null): Promise<void> {
    const jira = pass.guard(site.jira);
    const pipeline = pass.guard(this.options.pipeline);
    const asked = jiraOf(task)!;
    const issue = await jira.issue(asked.key);
    // The link as it is now: it may have been changed, or marked blocked, while Jira answered.
    const fresh = await pipeline.get(task.id);
    const link = jiraOf(fresh);
    if (!link || link.key !== asked.key || siteOfLink(link) !== siteOfLink(asked)) return;
    const next: JiraLink = { ...link, site: site.site, status: issue.status, priority: issue.priority, dueAt: issue.dueAt, issueType: issue.issueType, syncedAt: this.now().toISOString(), timeZone: timeZone ?? link.timeZone ?? null };
    const updated = await pipeline.setJira(task.id, next);
    // Written, so published, and its move recorded, whether or not the pass has ended since: the next poll would not see it move again.
    if (Number(updated.seq) !== Number(fresh.seq)) this.options.publish?.(updated);
    if (endedInJira(issue.status, issue.statusCategory) && !endedInJira(link.status, null) && next.status !== link.status) {
      await this.options.pipeline.record(task.id, "jira.moved", { status: issue.status, key: link.key, site: site.site });
    }
    if (this.options.tickets) {
      await pass
        .guard(this.options.tickets)
        .handle(canonicalTicketOf({ tool: "jira", issue: markMine(issue, await site.identity().then((me) => me.accountId, () => null)) }), updated, pass)
        .catch((error: unknown) => {
          if (isFenced(error)) throw error;
          this.warn(`jira watch: ticket events for ${link.key}: ${jiraWhy(error)}`);
        });
    }
    // The issue answers again: a transition JiraSync could not make last time may go through now.
    if (next.blocked && this.options.retryBlocked) {
      await pass.call(this.options.retryBlocked)(updated);
      const after = await this.options.pipeline.get(task.id);
      if (Number(after.seq) !== Number(updated.seq)) this.options.publish?.(after);
    }
  }

  /** Whether an error ends the site's pass: a refused token, a rate limit, or a site that was not reached. Anything else is one issue's. */
  private ends(site: JiraSite, error: unknown): boolean {
    if (error instanceof JiraAuthError) {
      if (!this.warnedAuth.has(site.site)) this.warn(`jira watch: ${site.site}: ${jiraWhy(error)}`);
      this.warnedAuth.add(site.site);
      return true;
    }
    if (error instanceof JiraRateLimitError || (error instanceof JiraError && error.status === null)) {
      this.warn(`jira watch: ${site.site}: ${jiraWhy(error)}; its tickets stay as last read`);
      return true;
    }
    return false;
  }

  /** Once a day inside the last two weeks of a site's token (as entered, or the date a 401 named): make a new one. */
  private warnExpiry(site: JiraSite): void {
    const at = site.expiry.at ? Date.parse(site.expiry.at) : NaN;
    if (Number.isNaN(at)) return;
    const now = this.now().getTime();
    if (at - now > EXPIRY_WARNING_MS) return;
    const last = this.lastExpiryWarning.get(site.site);
    if (last !== undefined && now - last < DAY_MS) return;
    this.lastExpiryWarning.set(site.site, now);
    const days = Math.max(0, Math.ceil((at - now) / DAY_MS));
    this.warn(`jira: the API token of ${site.site} ${days === 0 ? "has expired" : `expires in ${days} day(s)`} (${site.expiry.at}); make a new one at id.atlassian.com and store it`);
  }
}
