// The machine's own timers, and how they stop. The GitHub, Jira and Slack loops are in `domains.ts`.
import { GIT } from "@hardness/application/shared";
import { Container } from "../container.ts";
import { GraphWatch } from "@hardness/application/graph";
import { MINUTE_MS, Ticker } from "@hardness/application/inbox";
import type { Machine } from "./machine.ts";
import { startSlaTick } from "./sla-tick.ts";

export function startLoops(m: Machine): { stop: () => void } {
  const { config, policies, graph, pulls, knownRepos, incidentSources, changeEvidence, accessReview, incidentJob, vulns, statusReport } = m;
  /** The graph watch: each repo's graph is rebuilt when its default branch moves, and built when it has none. */
  m.graphWatch = new GraphWatch({
    graph,
    policies,
    repos: knownRepos,
    defaultHead: (repoPath) => Container.get(GIT).defaultHead(repoPath),
    skip: (repoPath) => pulls.isCloning(repoPath),
  });
  // The graph watch's ticker, started again when settings/machine changes its interval.
  let graphTicker: Ticker | null = null;
  let graphEvery: number | null = null;
  const startGraph = (): void => {
    graphTicker?.stop();
    graphEvery = config.graphIntervalSecs;
    graphTicker = config.agents && graphEvery !== null ? new Ticker(() => void m.graphWatch?.tick(), graphEvery * 1000) : null;
    if (graphTicker) {
      graphTicker.start();
      void m.graphWatch?.tick();
      console.log(`graph: each repo's code graph rebuilt when its default branch moves, checked every ${graphEvery}s`);
    } else {
      console.log("graph: off (its interval is off in settings/machine, or agents are off); stages run without a code graph");
    }
  };
  startGraph();
  const offGraph = m.settings.onChange(({ area }) => (area === "machine" && config.graphIntervalSecs !== graphEvery ? startGraph() : undefined));

  /** The monthly evidence job: a daily tick that builds the previous month once per repo (the cursor says which are done), and a first one shortly after boot. Never one long timer: Node clamps a delay over about 24.8 days to 1 ms. */
  const complianceTicker = config.complianceEvidence ? new Ticker(() => void changeEvidence.tick().catch((error: unknown) => console.warn("compliance evidence failed", error)), 24 * 60 * MINUTE_MS) : null;
  const complianceFirst = complianceTicker ? setTimeout(() => void changeEvidence.tick().catch((error: unknown) => console.warn("compliance evidence failed", error)), 2 * MINUTE_MS) : null;
  complianceFirst?.unref();
  complianceTicker?.start();
  console.log(complianceTicker ? "compliance: change-management evidence for each repo's previous month, checked daily; drafts wait in the Compliance view" : "compliance: monthly evidence off (MACHINE_COMPLIANCE_EVIDENCE=off); drafts still listed");
  /** The weekly status report: an hourly tick, since the cursor says whether the week is done and the job itself waits for its day and hour. */
  const statusTicker = config.statusReport.enabled && statusReport ? new Ticker(() => void statusReport.tick().catch((error: unknown) => console.warn("status report failed", error)), 60 * MINUTE_MS) : null;
  statusTicker?.start();
  console.log(statusTicker ? `status report: the previous week's report drafted on ${config.statusReport.day} from 08:00, checked hourly${config.statusReport.slackChannel && m.live.has("slack") ? ", summary to its Slack channel on approve" : config.statusReport.slackChannel ? ", wiki only (MACHINE_STATUS_SLACK_CHANNEL needs the Slack user token)" : ", wiki only (no MACHINE_STATUS_SLACK_CHANNEL)"}` : "status report: weekly job off (needs MACHINE_MANAGER_WIKI_REPO, and MACHINE_STATUS_REPORT is not off)");
  /** The quarterly access review: its own daily tick, since the cursor says which orgs are done with the quarter; it needs MACHINE_MANAGER_WIKI_REPO and says so once without it. */
  const accessTicker = config.accessReview ? new Ticker(() => void accessReview.tick().catch((error: unknown) => console.warn("compliance access review failed", error)), 24 * 60 * MINUTE_MS) : null;
  const accessFirst = accessTicker ? setTimeout(() => void accessReview.tick().catch((error: unknown) => console.warn("compliance access review failed", error)), 3 * MINUTE_MS) : null;
  accessFirst?.unref();
  accessTicker?.start();

  /** Read at each tick: a Jira or Slack credential may be stored while the machine runs. */
  const incidentSourceNames = () => Object.entries(incidentSources).filter(([, source]) => source).map(([name]) => name);
  const incidentTicker = config.incidents.enabled ? new Ticker(() => void (incidentSourceNames().length > 0 && incidentJob.tick().catch((error: unknown) => console.warn("incidents failed", error))), 5 * MINUTE_MS) : null;
  incidentTicker?.start();
  console.log(incidentTicker && incidentSourceNames().length > 0 ? `incidents: reading ${incidentSourceNames().join(", ")} every 5 minutes` : "incidents: nothing to read now (MACHINE_INCIDENTS=off, or no Sentry, Datadog, Jira or Slack channel configured)");

  const vulnsTicker = config.vulnTriage ? new Ticker(() => void vulns.tick().catch((error: unknown) => console.warn("compliance vulns failed", error)), 6 * 60 * MINUTE_MS) : null;
  const vulnsFirst = vulnsTicker ? setTimeout(() => void vulns.tick().catch((error: unknown) => console.warn("compliance vulns failed", error)), 3 * MINUTE_MS) : null;
  vulnsFirst?.unref();
  vulnsTicker?.start();
  console.log(vulnsTicker ? "compliance: Dependabot and code-scanning alerts become cards with deadlines, checked every 6 hours" : "compliance: alert triage off (MACHINE_VULN_TRIAGE=off)");
  const slaTicker = startSlaTick(m);
  return {
    stop: () => {
      slaTicker.stop();
      offGraph();
      graphTicker?.stop();
      complianceTicker?.stop();
      incidentTicker?.stop();
      vulnsTicker?.stop();
      if (vulnsFirst) clearTimeout(vulnsFirst);
      if (complianceFirst) clearTimeout(complianceFirst);
      accessTicker?.stop();
      statusTicker?.stop();
      if (accessFirst) clearTimeout(accessFirst);
    },
  };
}
