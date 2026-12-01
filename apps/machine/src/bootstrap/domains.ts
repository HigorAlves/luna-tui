// The GitHub, Jira and Slack loops: which there are, when each can run, and what a changed credential or setting does to them.
import { existsSync } from "node:fs";
import { readdir } from "node:fs/promises";
import type { CredentialKind } from "@hardness/contracts";

import { toTask } from "../adapters/http/serialize.ts";
import { SocketMode } from "../adapters/slack/socket-mode.ts";
import { type DomainLoop, DomainLoops } from "../application/domain-loops.ts";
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

function githubLoops(m: Machine): DomainLoop[] {
  const { config, pulls, prWatch, github, repoMap, classifier, ticketMachine, policies } = m;
  const { repos, intervalMs, label } = config.githubPoll;
  return [
    { name: "pull requests", ready: () => config.githubPrs.enabled, start: () => pulls.start(), stop: () => pulls.stop(), settled: () => pulls.settled() },
    // A card that watches its PR needs no PR inbox: `MACHINE_GITHUB_PRS=off` leaves it on.
    { name: "PR watch", start: () => prWatch.start(), stop: () => prWatch.stop(), settled: () => prWatch.settled() },
    fresh("issue intake", () => new GitHubIntake({ pipeline: m.pipeline, github, repos, label, intervalMs, resolveRepo: (repo) => repoMap.resolve(repo), classifier, tickets: ticketMachine, ticketsAuto: async (repoPath) => (await policies.for(repoPath)).factory.tickets.auto === "on" }), { ready: () => repos.length > 0 }),
  ];
}

function slackLoops(m: Machine): DomainLoop[] {
  const { config, slackApi, slackInbox } = m;
  const { digestAt } = config.slackInbox;
  const ready = () => config.slackInbox.enabled && m.live.has("slack");
  return [
    { name: "inbox", ready, start: () => slackInbox.start(), stop: () => slackInbox.stop(), settled: () => slackInbox.settled() },
    fresh("socket", () => new SocketMode({ openSocket: () => slackApi.openSocket(m.live.appToken() ?? ""), onEvent: (event) => slackInbox.handleSocketEvent(event), onState: (state) => slackInbox.setSocketState(state) }), { ready: () => ready() && m.live.appToken() !== null }),
    ...(digestAt ? [fresh("digest", () => dailyAt(digestAt, () => slackInbox.postDigest()), { ready })] : []),
  ];
}

function jiraLoops(m: Machine): DomainLoop[] {
  const { config, bus, policies, jiraApi, jiraExpiry, agentDeps, classifier, ticketMachine, ticketEvents, questionnaires } = m;
  const ready = () => config.jiraEnabled && m.live.has("jira");
  const triager = agentDeps ? createJiraTriager(agentDeps) : null;
  return [
    // The linked issues, refreshed every five minutes.
    fresh(
      "issue watch",
      () =>
        new JiraWatch({
          pipeline: m.pipeline,
          jira: jiraApi,
          tickets: ticketEvents,
          intervalMs: 5 * MINUTE_MS,
          expiry: jiraExpiry,
          retryBlocked: (task) => m.jiraSync.retry(task),
          publish: (task) =>
            void Promise.all([m.slaClocks.for(task), m.pipeline.glance(task.id)]).then(([sla, glance]) => bus.publish({ type: "task.updated", task: toTask(task, null, sla, glance), seq: Number(task.seq) })),
        }),
      { ready },
    ),
    // Each repo's intake JQL, polled at its own `every`.
    fresh(
      "intake",
      () =>
        new JiraIntake({
          questionnaires,
          pipeline: m.pipeline,
          jira: jiraApi,
          policies,
          triager,
          classifier,
          tickets: ticketMachine,
          // Every checkout the machine knows: the repo map, the repos dir, and the repos of existing tasks.
          repos: async () => {
            const known = [...Object.values(config.repoMap), ...(await reposUnder(config.reposDir, { readdir, exists: existsSync }))];
            for (const task of await m.pipeline.list()) if (task.repoPath) known.push(task.repoPath);
            return [...new Set(known)];
          },
        }),
      { ready },
    ),
  ];
}

/** Built before the API serves, so a change that comes with its first request is not missed. */
export function buildDomains(m: Machine): { start: () => Promise<void>; stop: () => Promise<void> } {
  const of = (kind: CredentialKind, loops: DomainLoop[]) => new DomainLoops({ name: kind, enabled: () => m.settings.enabled(kind), loops });
  const loops = { github: of("github", githubLoops(m)), jira: of("jira", jiraLoops(m)), slack: of("slack", slackLoops(m)) };
  const off = hotSwap({ settings: m.settings, credentials: m.serviceCredentials, live: m.live, loops, publish: (message) => m.bus.publish(message) });
  const all = Object.entries(loops);
  return {
    start: async () => {
      for (const [kind, domain] of all) {
        await domain.reconcile();
        const why = m.settings.enabled(kind as CredentialKind) ? "no credential, or turned off in the environment" : `off in its settings (PATCH /settings/${kind})`;
        console.log(domain.names.length > 0 ? `${kind}: ${domain.names.join(", ")} running` : `${kind}: no loop runs, ${why}`);
      }
      if (m.settings.enabled("github") && m.config.githubPrs.enabled) console.log(`github prs: polling every open PR involving you every ${m.config.githubPrs.intervalMs / 1000}s, every open PR in your repos every ${m.config.githubPrs.allIntervalMs / 1000}s`);
    },
    stop: async () => {
      off();
      await Promise.all(all.map(([, domain]) => domain.close()));
    },
  };
}
