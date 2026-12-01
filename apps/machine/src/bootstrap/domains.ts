// The GitHub, Jira and Slack loops: which there are, when each can run, and what a changed credential or setting does to them.
import { existsSync } from "node:fs";
import { readdir } from "node:fs/promises";
import type { CredentialKind } from "@hardness/contracts";

import { toTask } from "../adapters/http/serialize.ts";
import { SocketMode } from "../adapters/slack/socket-mode.ts";
import { type DomainLoop, DomainLoops } from "../application/domain-loops.ts";
import type { Fence } from "../application/fence.ts";
import { GitHubIntake } from "../application/intake.ts";
import { JiraIntake, reposUnder } from "../application/jira-intake.ts";
import { JiraWatch } from "../application/jira-watch.ts";
import { createJiraTriager } from "../application/stages/jira-intake-runner.ts";
import { MINUTE_MS } from "../application/ticker.ts";
import { hotSwap } from "./hot-swap.ts";
import type { Machine } from "./machine.ts";

/** A loop whose class runs once: each start builds another. */
function fresh<T extends { start(): void | Promise<void>; stop(): void }>(name: string, build: () => T, over: Partial<DomainLoop> = {}): DomainLoop {
  let running: T | undefined;
  return {
    name,
    start: () => {
      running = build();
      // A socket's first connect is not waited for: it keeps trying by itself.
      void running.start();
    },
    stop: () => {
      running?.stop();
      running = undefined;
    },
    ...over,
  };
}

/** Runs `post` at `HH:MM` local time, every day. */
export function dailyAt({ hour, minute }: { hour: number; minute: number }, post: () => Promise<unknown>): { start(): void; stop(): void } {
  let timer: NodeJS.Timeout | undefined;
  const schedule = () => {
    const now = new Date();
    const next = new Date(now);
    next.setHours(hour, minute, 0, 0);
    if (next <= now) next.setDate(next.getDate() + 1);
    timer = setTimeout(() => {
      post().catch((error: unknown) => console.warn("slack inbox: digest failed", error));
      schedule();
    }, next.getTime() - now.getTime());
    timer.unref();
  };
  return { start: schedule, stop: () => clearTimeout(timer) };
}

/** How long until a service that could not be reached is asked again who a credential is. */
const FILL_AGAIN_MS = MINUTE_MS;

/** A poller that is built once and started and stopped as often as its domain is: what it remembers stays. */
const poller = <T extends { start(): void; stop(): void; settled(): Promise<void>; fence: Fence; forget?(): void }>(name: string, loop: T, ready?: () => boolean): DomainLoop => ({
  name,
  start: () => loop.start(),
  stop: () => loop.stop(),
  settled: () => loop.settled(),
  fence: loop.fence,
  forget: () => loop.forget?.(),
  ...(ready ? { ready } : {}),
});

function githubLoops(m: Machine): DomainLoop[] {
  const { config, pulls, prWatch, github, repoMap, classifier, ticketMachine, policies } = m;
  const { repos, intervalMs, label } = config.githubPoll;
  const intake = new GitHubIntake({ pipeline: m.pipeline, github, repos, label, intervalMs, resolveRepo: (repo) => repoMap.resolve(repo), classifier, tickets: ticketMachine, ticketsAuto: async (repoPath) => (await policies.for(repoPath)).factory.tickets.auto === "on" });
  return [
    // With no credential the list says so: it is polled all the same.
    poller("pull requests", pulls, () => config.githubPrs.enabled),
    // A card that watches its PR needs no PR inbox: `MACHINE_GITHUB_PRS=off` leaves it on.
    poller("PR watch", prWatch, () => m.live.has("github")),
    poller("issue intake", intake, () => repos.length > 0 && m.live.has("github")),
  ];
}

function slackLoops(m: Machine): DomainLoop[] {
  const { config, slackApi, slackInbox } = m;
  const { digestAt } = config.slackInbox;
  const ready = () => config.slackInbox.enabled && m.live.has("slack");
  return [
    poller("inbox", slackInbox, ready),
    fresh("socket", () => new SocketMode({ openSocket: () => slackApi.openSocket(m.live.appToken() ?? ""), onEvent: (event) => slackInbox.handleSocketEvent(event), onState: (state) => slackInbox.setSocketState(state) }), { ready: () => ready() && m.live.appToken() !== null }),
    // A digest under way is fenced with the inbox, which posts it.
    ...(digestAt ? [fresh("digest", () => dailyAt(digestAt, () => slackInbox.postDigest()), { ready, fence: slackInbox.fence })] : []),
  ];
}

function jiraLoops(m: Machine): DomainLoop[] {
  const { config, bus, policies, jiraApi, jiraExpiry, agentDeps, classifier, ticketMachine, ticketEvents, questionnaires } = m;
  const ready = () => config.jiraEnabled && m.live.has("jira");
  // The linked issues, refreshed every five minutes.
  const watch = new JiraWatch({
    pipeline: m.pipeline,
    jira: jiraApi,
    tickets: ticketEvents,
    intervalMs: 5 * MINUTE_MS,
    expiry: jiraExpiry,
    retryBlocked: (task) => m.jiraSync.retry(task),
    publish: (task) =>
      void Promise.all([m.slaClocks.for(task), m.pipeline.glance(task.id)]).then(([sla, glance]) => bus.publish({ type: "task.updated", task: toTask(task, null, sla, glance, m.pipeline.budgetOf(task)), seq: Number(task.seq) })),
  });
  // Each repo's intake JQL, polled at its own `every`.
  const intake = new JiraIntake({
    questionnaires,
    pipeline: m.pipeline,
    jira: jiraApi,
    policies,
    triager: agentDeps ? createJiraTriager(agentDeps) : null,
    classifier,
    tickets: ticketMachine,
    // Every checkout the machine knows: the repo map, the repos dir, and the repos of existing tasks.
    repos: async () => {
      const known = [...Object.values(config.repoMap), ...(await reposUnder(config.reposDir, { readdir, exists: existsSync }))];
      for (const task of await m.pipeline.list()) if (task.repoPath) known.push(task.repoPath);
      return [...new Set(known)];
    },
  });
  return [poller("issue watch", watch, ready), poller("intake", intake, ready)];
}

/** Built before the API serves, so a change that comes with its first request is not missed. */
export function buildDomains(m: Machine): { start: () => Promise<void>; stop: () => Promise<void>; running: () => Record<CredentialKind, string[]> } {
  const of = (kind: CredentialKind, loops: DomainLoop[]) => new DomainLoops({ name: kind, enabled: () => m.settings.enabled(kind), loops });
  const loops = { github: of("github", githubLoops(m)), jira: of("jira", jiraLoops(m)), slack: of("slack", slackLoops(m)) };
  let site = m.live.jiraSite();
  const apply = (kind: CredentialKind) => {
    m.live.apply(kind);
    if (kind === "github") {
      // Another account: what the ship watch, the CI watch and the replies under way had read as the last one is not acted on.
      m.githubFence.renew();
      m.replies.renew();
    }
    if (kind !== "jira" || site === m.live.jiraSite()) return;
    // Another site: a reaction that began on the last one, or waits its turn, must not reach an issue of the same key there.
    site = m.live.jiraSite();
    m.jiraSync.fence.renew();
  };
  const again = new Map<CredentialKind, NodeJS.Timeout>();
  let stopped = false;
  /** Who the credential is: asked again after a while when the service could not be reached, as long as the area is on. */
  const fill = (kind: CredentialKind): void => {
    clearTimeout(again.get(kind));
    if (stopped || !m.settings.enabled(kind)) return;
    void m.serviceCredentials.fill(kind).then(
      (asked) => {
        if (asked !== "again" || stopped) return;
        const timer = setTimeout(() => fill(kind), FILL_AGAIN_MS);
        timer.unref();
        again.set(kind, timer);
      },
      (error: unknown) => console.warn(`credentials: ${kind} could not be asked who it is`, error),
    );
  };
  const off = hotSwap({ settings: m.settings, credentials: m.serviceCredentials, live: { stale: m.live.stale, apply }, loops, publish: (message) => m.bus.publish(message), fill });
  const offTickets = m.settings.onChange(({ area }) => {
    if (area !== "tickets" || m.settings.enabled("tickets")) return;
    m.githubFence.renew();
    m.replies.renew();
  });
  const all = Object.entries(loops);
  return {
    start: async () => {
      for (const [kind, domain] of all) {
        await domain.reconcile();
        fill(kind as CredentialKind);
        const why = m.settings.enabled(kind as CredentialKind) ? "no credential, or turned off in the environment" : m.settings.undecided().includes(kind as CredentialKind) ? `undecided until a credential is there, or PATCH /settings/${kind}` : `off in its settings (PATCH /settings/${kind})`;
        console.log(domain.names.length > 0 ? `${kind}: ${domain.names.join(", ")} running` : `${kind}: no loop runs, ${why}`);
      }
      if (m.settings.enabled("github") && m.config.githubPrs.enabled) console.log(`github prs: polling every open PR involving you every ${m.config.githubPrs.intervalMs / 1000}s, every open PR in your repos every ${m.config.githubPrs.allIntervalMs / 1000}s`);
    },
    running: () => ({ github: loops.github.names, jira: loops.jira.names, slack: loops.slack.names }),
    stop: async () => {
      stopped = true;
      for (const timer of again.values()) clearTimeout(timer);
      off();
      offTickets();
      await Promise.all(all.map(([, domain]) => domain.close()));
    },
  };
}
