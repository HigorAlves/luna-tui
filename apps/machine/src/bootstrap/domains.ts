// The GitHub, Jira and Slack loops: which there are, when each can run, and what a changed credential or setting does to them.
import type { CredentialKind } from "@hardness/contracts";

import { type DomainLoop, DomainLoops } from "@hardness/application/projects";
import type { Fence } from "@hardness/application/ops";
import { GitHubIntake } from "@hardness/application/github";
import { MINUTE_MS } from "@hardness/application/inbox";
import { hotSwap } from "./hot-swap.ts";
import type { Machine } from "./machine.ts";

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

function githubLoops(m: Machine): { loops: DomainLoop[]; intake: GitHubIntake } {
  const { config, pulls, prWatch, github, repoMap, classifier, ticketMachine, policies } = m;
  // The repositories, the label and the interval are read at each use: settings/machine may change them (the intake starts again for a new interval).
  const poll = config.githubPoll;
  const intake = new GitHubIntake({
    pipeline: m.pipeline,
    github,
    get repos() {
      return poll.repos;
    },
    get label() {
      return poll.label;
    },
    get intervalMs() {
      return poll.intervalMs;
    },
    active: async (repo) => m.repoActive(await repoMap.resolve(repo)),
    resolveRepo: (repo) => repoMap.resolve(repo), classifier, tickets: ticketMachine, ticketsAuto: async (repoPath) => (await policies.for(repoPath)).factory.tickets.auto === "on" });
  const loops = [
    // With no credential the list says so: it is polled all the same.
    poller("pull requests", pulls, () => config.githubPrs.enabled),
    // A card that watches its PR needs no PR inbox: `MACHINE_GITHUB_PRS=off` leaves it on.
    poller("PR watch", prWatch, () => m.live.has("github")),
    poller("issue intake", intake, () => poll.repos.length > 0 && m.live.has("github")),
  ];
  return { loops, intake };
}

/** The linked issues' watch and each repository's intake, over every site; the sync goes by settings/tickets (`areas/index.ts`). */
const JIRA_NAMES: Record<string, string> = { "jira watch": "issue watch", "jira intake": "intake" };
function jiraLoops(m: Machine): DomainLoop[] {
  const ready = () => m.config.jiraEnabled && m.live.has("jira");
  return m.jira.loops.filter((loop) => loop.gate === "jira").map((loop) => ({ ...loop, name: JIRA_NAMES[loop.name] ?? loop.name, ready }));
}

/** Built before the API serves, so a change that comes with its first request is not missed. */
export function buildDomains(m: Machine): { start: () => Promise<void>; stop: () => Promise<void>; running: () => Record<CredentialKind, string[]> } {
  const of = (kind: CredentialKind, loops: DomainLoop[]) => new DomainLoops({ name: kind, enabled: () => m.settings.enabled(kind), loops });
  const { loops: github, intake } = githubLoops(m);
  const loops = { github: of("github", github), jira: of("jira", jiraLoops(m)), slack: of("slack", []) };
  const apply = (kind: CredentialKind) => {
    m.live.apply(kind);
    if (kind === "github") {
      // Another account: what the ship watch, the CI watch and the replies under way had read as the last one is not acted on.
      m.githubFence.renew();
      m.replies.renew();
    }
    // What went on with a secret that is not in use any more ends at once, on each site for itself.
    if (kind === "jira") m.jira.credentialsChanged();
  };
  const again = new Map<CredentialKind, NodeJS.Timeout>();
  let stopped = false;
  /** Who the credential is: asked again after a while when the service could not be reached, as long as the area is on. */
  const fill = (kind: CredentialKind): void => {
    clearTimeout(again.get(kind));
    // Slack's hub asks each workspace by itself.
    if (stopped || kind === "slack" || !m.settings.enabled(kind)) return;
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
    m.replies.renew();
    // What the Ticket Machine reads now is not kept; what a person tapped is.
    m.ticketMachine.stop();
  });
  // Another account was chosen for a repository: to what runs, that is another credential. The passes end before the choice is answered; the pollers begin again by
  // themselves after it.
  const offPicks = m.live.picks.onChange(() => {
    m.githubFence.renew();
    m.replies.renew();
    for (const loop of github) loop.fence?.renew();
    void loops.github.swap(() => apply("github")).catch((error: unknown) => console.warn("github: the loops did not start again after a choice of account", error));
  });
  // settings/machine changed: a new intake interval starts the intake again, and the loops that need repositories start or stop with them.
  let intakeEvery = m.config.githubPoll.intervalMs;
  const offMachine = m.settings.onChange(async ({ area }) => {
    if (area !== "machine") return;
    if (m.config.githubPoll.intervalMs !== intakeEvery) {
      intakeEvery = m.config.githubPoll.intervalMs;
      intake.restart();
    }
    await loops.github.reconcile();
  });
  const all = Object.entries(loops);
  return {
    start: async () => {
      for (const [kind, domain] of all) {
        if (kind === "slack") continue;
        await domain.reconcile();
        fill(kind as CredentialKind);
        const why = m.settings.enabled(kind as CredentialKind) ? "no credential, or turned off in the environment" : m.settings.undecided().includes(kind as CredentialKind) ? `undecided until a credential is there, or PATCH /settings/${kind}` : `off in its settings (PATCH /settings/${kind})`;
        console.log(domain.names.length > 0 ? `${kind}: ${domain.names.join(", ")} running` : `${kind}: no loop runs, ${why}`);
      }
      if (m.settings.enabled("github") && m.config.githubPrs.enabled) console.log(`github prs: polling every open PR involving you every ${m.config.githubPrs.intervalMs / 1000}s, every open PR in your repos every ${m.config.githubPrs.allIntervalMs / 1000}s`);
    },
    running: () => ({ github: loops.github.names, jira: loops.jira.names, slack: m.slack.hub.running }),
    stop: async () => {
      stopped = true;
      for (const timer of again.values()) clearTimeout(timer);
      off();
      offTickets();
      offPicks();
      offMachine();
      await Promise.all(all.map(([, domain]) => domain.close()));
    },
  };
}
