// GitHub pull requests: the inbox's poller, one PR on demand, the watch of a card's PR and the tasks an action makes.
import { FACTORY_DEFAULTS, PrAction, type PullRequest, isTerminal } from "@hardness/contracts";
import { syncPrHead } from "@hardness/adapters/git";
import { Container } from "../container.ts";
import { GIT, PROCESS } from "@hardness/application/shared";
import { originSlugOf } from "@hardness/adapters/git";
import { exec } from "@hardness/adapters/process";
import { PrDesk } from "@hardness/application/github";
import { createPrTask } from "@hardness/application/github";
import { PrWatch } from "@hardness/application/github";
import { GitHubPulls, taskChangeOf } from "@hardness/application/github";
import { learnAtMerge } from "@hardness/application/agents";
import { firstOnPr } from "@hardness/domain/github";
import { pushBranch } from "@hardness/application/ship";
import type { Machine } from "./machine.ts";

export function buildPulls(m: Machine): Pick<Machine, "pulls" | "prDesk" | "prWatch" | "prTasks"> {
  const { config, policies, decisionTruth, github, bus, repoMap } = m;
  const pulls = new GitHubPulls({
    github,
    process: Container.get(PROCESS),
    accounts: (pass) => m.live.routed.accounts(pass),
    routing: () => m.live.routed.routing(),
    // Read at each poll: settings/machine may change it.
    get intervalMs() {
      return config.githubPrs.intervalMs;
    },
    allIntervalMs: config.githubPrs.allIntervalMs,
    resolveRepo: (repo) => repoMap.resolve(repo),
    rememberRepo: (repo, path) => repoMap.remember(repo, path),
    findTask: async (repo, number) => {
      // A task that runs shows first; a card only watching the PR (`pr_watch`) shows when nothing runs, so the row says what a key will do.
      const open = (await m.pipeline.findOpenBySource(repo, number, "github_pr")).filter((t) => !isTerminal(t.state));
      const task = firstOnPr(open);
      const route = task ? PrAction.safeParse(task.route) : null;
      return task && route?.success ? { id: task.id, state: task.state, route: route.data } : null;
    },
    publish: (snapshot) => bus.publish({ type: "github.prs", snapshot }),
    publishAll: (snapshot) => bus.publish({ type: "github.prs.all", snapshot }),
    publishActivity: (activity) => bus.publish({ type: "github.activity", activity }),
  });
  // A PR task that is created, moves or is deleted shows on its PR at once, not at the next poll.
  bus.subscribe((message) => {
    const change = taskChangeOf(message);
    if (change) void pulls.taskChanged(change);
  });
  /** One PR on demand for a client: its detail, Ready for review, a branch's PR, search, and a branch pushed with its PR opened. */
  const prDesk = new PrDesk({
    github,
    reposDir: config.reposDir,
    repoll: () => pulls.pollOnce(),
    accountOf: (slug) => m.live.routed.require(slug),
    originOf: originSlugOf,
    push: (branch, cwd) => pushBranch(Container.get(GIT), exec, branch, cwd),
  });
  /** Cards at `pr_watch` wait for their PR's merge or close; this loop reads each PR on the poller's interval and moves the card. */
  const prWatch = new PrWatch({
    github,
    get intervalMs() {
      return config.githubPrs.intervalMs;
    },
    watching: async () =>
      (await m.pipeline.watching()).flatMap((task) =>
        task.source?.kind === "github_pr" ? [{ id: task.id, route: task.route, repoPath: task.repoPath, source: { repo: task.source.repo, number: task.source.number }, since: task.stateSince ?? task.updatedAt, ...(task.retries.watchKey ? { watchKey: task.retries.watchKey } : {}) }] : [],
      ),
    // A card that loops back works on the PR's head as it is now; a workspace that cannot be moved there (unpushed commits) leaves the card watching, key unspent.
    sync: async (card) => {
      const task = await m.pipeline.get(card.id);
      if (task.repoPath && task.worktreePath && task.source?.kind === "github_pr") await syncPrHead(task.repoPath, task.source.headRef, task.worktreePath);
    },
    send: (id, what, key) => m.pipeline.prWatch(id, what, key),
    // A review's resolved threads still resolved at the merge confirm the decisions that resolved them.
    onMerged: (card, source) => (card.route === "review" ? learnAtMerge({ stateDir: config.stateDir, truth: decisionTruth, github }, card.id, source.repo, source.number) : Promise.resolve()),
    active: (repoPath) => m.repoActive(repoPath),
    policy: async (repoPath) => (repoPath ? (await policies.for(repoPath)).factory.review : FACTORY_DEFAULTS.review),
  });
  const prTasks = {
    // The screen is built later, in `tickets.ts`, so it is read at call time.
    dispatch: (pr: PullRequest, action: PrAction, options?: { release?: boolean }) =>
      createPrTask({ worktreesDir: config.worktreesDir, git: Container.get(GIT), pipeline: m.pipeline, requireAccount: (repo) => m.live.routed.require(repo), github, screen: { screen: (ticket, repoPath) => m.ticketScreen.screen(ticket, repoPath) } }, pr, action, options),
  };
  return { pulls, prDesk, prWatch, prTasks };
}
