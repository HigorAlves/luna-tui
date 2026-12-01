// Every loop the machine runs on a timer, and how they stop.
import { existsSync } from "node:fs";
import { readdir } from "node:fs/promises";
import { toTask } from "../adapters/http/serialize.ts";
import { SocketMode } from "../adapters/slack/socket-mode.ts";
import { GraphWatch } from "../application/graph-watch.ts";
import { GitHubIntake } from "../application/intake.ts";
import { JiraIntake, reposUnder } from "../application/jira-intake.ts";
import { JiraWatch } from "../application/jira-watch.ts";
import { createJiraTriager } from "../application/stages/jira-intake-runner.ts";
import { MINUTE_MS, Ticker } from "../application/ticker.ts";
import type { Machine } from "./machine.ts";
import { startSlaTick } from "./sla-tick.ts";

export function startLoops(m: Machine): { stop: () => void } {
  const { config, policies, github, bus, graph, jiraApi, slackApi, repoMap, agentDeps, jiraExpiry, pulls, prWatch, triager, slackInbox, classifier, ticketMachine, ticketEvents, knownRepos, incidentSources, changeEvidence, accessReview, incidentJob, questionnaires, vulns, statusReport } = m;
  if (config.githubPrs.enabled) {
    console.log(`github prs: polling every open PR involving you every ${config.githubPrs.intervalMs / 1000}s, every open PR in your repos every ${config.githubPrs.allIntervalMs / 1000}s`);
    pulls.start();
    prWatch.start();
  }

  let socket: SocketMode | undefined;
  let digestTimer: NodeJS.Timeout | undefined;
  if (config.slackInbox.enabled && config.slackInbox.userToken) {
    const { intervalMs, appToken, digestAt } = config.slackInbox;
    console.log(`slack inbox: polling mentions, DMs, threads and watches every ${intervalMs / 1000}s${triager ? " · triage by the slack_triage pack (haiku)" : " · agents off, no triage"}${appToken ? " · Socket Mode on" : ""}`);
    slackInbox.start();
    if (appToken) {
      socket = new SocketMode({
        openSocket: () => slackApi.openSocket(appToken),
        onEvent: (event) => slackInbox.handleSocketEvent(event),
        onState: (state) => slackInbox.setSocketState(state),
      });
      void socket.start();
    }
    if (digestAt) {
      /** Posts the digest to your own DM at `HH:MM` local time, every day. */
      const scheduleDigest = () => {
        const now = new Date();
        const next = new Date(now);
        next.setHours(digestAt.hour, digestAt.minute, 0, 0);
        if (next <= now) next.setDate(next.getDate() + 1);
        digestTimer = setTimeout(() => {
          slackInbox.postDigest().catch((error: unknown) => console.warn("slack inbox: digest failed", error));
          scheduleDigest();
        }, next.getTime() - now.getTime());
        digestTimer.unref();
      };
      scheduleDigest();
    }
  } else if (config.slackInbox.enabled) {
    console.log("slack inbox: off until MACHINE_SLACK_USER_TOKEN is set");
  }

  let intake: GitHubIntake | undefined;
  if (config.githubPoll.repos.length > 0) {
    const { repos, intervalMs, label } = config.githubPoll;
    intake = new GitHubIntake({ pipeline: m.pipeline, github, repos, label, intervalMs, resolveRepo: (repo) => repoMap.resolve(repo), classifier, tickets: ticketMachine, ticketsAuto: async (repoPath) => (await policies.for(repoPath)).factory.tickets.auto === "on" });
    console.log(`github intake: polling ${repos.join(", ")} every ${intervalMs / 1000}s for ${label}`);
    intake.start();
  }

  /** Jira: the linked issues refreshed every five minutes, and each repo's intake JQL polled at its own `every`. */
  let jiraWatch: JiraWatch | undefined;
  let jiraIntake: JiraIntake | undefined;
  if (config.jira) {
    jiraWatch = new JiraWatch({
      pipeline: m.pipeline,
      jira: jiraApi,
      tickets: ticketEvents,
      intervalMs: 5 * MINUTE_MS,
      expiry: jiraExpiry,
      retryBlocked: (task) => m.jiraSync.retry(task),
      publish: (task) =>
        void Promise.all([m.slaClocks.for(task), m.pipeline.glance(task.id)]).then(([sla, glance]) => bus.publish({ type: "task.updated", task: toTask(task, null, sla, glance), seq: Number(task.seq) })),
    });
    jiraWatch.start();
    const jiraTriager = agentDeps ? createJiraTriager(agentDeps) : null;
    jiraIntake = new JiraIntake({
      questionnaires,
      pipeline: m.pipeline,
      jira: jiraApi,
      policies,
      triager: jiraTriager,
      classifier,
      tickets: ticketMachine,
      // Every checkout the machine knows: the repo map, the repos dir, and the repos of existing tasks.
      repos: async () => {
        const known = [...Object.values(config.repoMap), ...(await reposUnder(config.reposDir, { readdir, exists: existsSync }))];
        for (const task of await m.pipeline.list()) if (task.repoPath) known.push(task.repoPath);
        return [...new Set(known)];
      },
    });
    jiraIntake.start();
    console.log(`jira: ${config.jira.site} · linked issues refreshed every 5m · intake per repo's luna.yaml${jiraTriager ? " through the jira_intake pack (sonnet)" : " (agents off: issues imported as written)"}`);
  } else {
    console.log("jira: off until MACHINE_JIRA_SITE, MACHINE_JIRA_EMAIL and MACHINE_JIRA_TOKEN are set");
  }

  /** The graph watch: each repo's graph is rebuilt when its default branch moves, and built when it has none. */
  m.graphWatch = new GraphWatch({
    graph,
    policies,
    repos: knownRepos,
    skip: (repoPath) => pulls.isCloning(repoPath),
  });
  const graphTicker = config.agents && config.graphIntervalSecs !== null ? new Ticker(() => void m.graphWatch?.tick(), config.graphIntervalSecs * 1000) : null;
  if (graphTicker) {
    graphTicker.start();
    void m.graphWatch?.tick();
    console.log(`graph: each repo's code graph rebuilt when its default branch moves, checked every ${config.graphIntervalSecs}s`);
  } else {
    console.log("graph: off (MACHINE_GRAPH_INTERVAL=off or agents off); stages run without a code graph");
  }

  /** The monthly evidence job: a daily tick that builds the previous month once per repo (the cursor says which are done), and a first one shortly after boot. Never one long timer: Node clamps a delay over about 24.8 days to 1 ms. */
  const complianceTicker = config.complianceEvidence ? new Ticker(() => void changeEvidence.tick().catch((error: unknown) => console.warn("compliance evidence failed", error)), 24 * 60 * MINUTE_MS) : null;
  const complianceFirst = complianceTicker ? setTimeout(() => void changeEvidence.tick().catch((error: unknown) => console.warn("compliance evidence failed", error)), 2 * MINUTE_MS) : null;
  complianceFirst?.unref();
  complianceTicker?.start();
  console.log(complianceTicker ? "compliance: change-management evidence for each repo's previous month, checked daily; drafts wait in the Compliance view" : "compliance: monthly evidence off (MACHINE_COMPLIANCE_EVIDENCE=off); drafts still listed");
  /** The weekly status report: an hourly tick, since the cursor says whether the week is done and the job itself waits for its day and hour. */
  const statusTicker = config.statusReport.enabled && statusReport ? new Ticker(() => void statusReport.tick().catch((error: unknown) => console.warn("status report failed", error)), 60 * MINUTE_MS) : null;
  statusTicker?.start();
  console.log(statusTicker ? `status report: the previous week's report drafted on ${config.statusReport.day} from 08:00, checked hourly${config.statusReport.slackChannel && config.slackInbox.userToken ? ", summary to its Slack channel on approve" : config.statusReport.slackChannel ? ", wiki only (MACHINE_STATUS_SLACK_CHANNEL needs the Slack user token)" : ", wiki only (no MACHINE_STATUS_SLACK_CHANNEL)"}` : "status report: weekly job off (needs MACHINE_MANAGER_WIKI_REPO, and MACHINE_STATUS_REPORT is not off)");
  /** The quarterly access review: its own daily tick, since the cursor says which orgs are done with the quarter; it needs MACHINE_MANAGER_WIKI_REPO and says so once without it. */
  const accessTicker = config.accessReview ? new Ticker(() => void accessReview.tick().catch((error: unknown) => console.warn("compliance access review failed", error)), 24 * 60 * MINUTE_MS) : null;
  const accessFirst = accessTicker ? setTimeout(() => void accessReview.tick().catch((error: unknown) => console.warn("compliance access review failed", error)), 3 * MINUTE_MS) : null;
  accessFirst?.unref();
  accessTicker?.start();

  const incidentSourceNames = Object.entries(incidentSources).filter(([, v]) => v).map(([k]) => k);
  const incidentTicker = config.incidents.enabled && incidentSourceNames.length > 0 ? new Ticker(() => void incidentJob.tick().catch((error: unknown) => console.warn("incidents failed", error)), 5 * MINUTE_MS) : null;
  incidentTicker?.start();
  console.log(incidentTicker ? `incidents: reading ${incidentSourceNames.join(", ")} every 5 minutes` : "incidents: off (MACHINE_INCIDENTS=off, or no Sentry, Datadog, Jira or Slack channel configured)");

  const vulnsTicker = config.vulnTriage ? new Ticker(() => void vulns.tick().catch((error: unknown) => console.warn("compliance vulns failed", error)), 6 * 60 * MINUTE_MS) : null;
  const vulnsFirst = vulnsTicker ? setTimeout(() => void vulns.tick().catch((error: unknown) => console.warn("compliance vulns failed", error)), 3 * MINUTE_MS) : null;
  vulnsFirst?.unref();
  vulnsTicker?.start();
  console.log(vulnsTicker ? "compliance: Dependabot and code-scanning alerts become cards with deadlines, checked every 6 hours" : "compliance: alert triage off (MACHINE_VULN_TRIAGE=off)");
  const slaTicker = startSlaTick(m);
  return {
    stop: () => {
      intake?.stop();
      jiraWatch?.stop();
      jiraIntake?.stop();
      slaTicker.stop();
      graphTicker?.stop();
      complianceTicker?.stop();
      incidentTicker?.stop();
      vulnsTicker?.stop();
      if (vulnsFirst) clearTimeout(vulnsFirst);
      if (complianceFirst) clearTimeout(complianceFirst);
      accessTicker?.stop();
      statusTicker?.stop();
      if (accessFirst) clearTimeout(accessFirst);
      pulls.stop();
      prWatch.stop();
      slackInbox.stop();
      socket?.stop();
      if (digestTimer) clearTimeout(digestTimer);
    },
  };
}
