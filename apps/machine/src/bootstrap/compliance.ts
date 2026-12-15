// The manager's work (RFC 0008): drafts, evidence, access reviews, incidents, questionnaires, alerts, release notes and the weekly status.
import { createDatadog } from "@hardness/adapters/datadog";
import { sharedWiki } from "@hardness/adapters/git";
import { originSlugOf } from "@hardness/adapters/git";
import { computeMetrics } from "@hardness/adapters/persistence";
import { createSentry } from "@hardness/adapters/sentry";
import { AccessReview, accessSlicesWriter } from "@hardness/application/compliance";
import { breachAssessor } from "@hardness/application/compliance";
import { breachCards } from "@hardness/application/compliance";
import { ChangeEvidence } from "@hardness/application/compliance";
import { INTAKE_CLIENT } from "@hardness/application/agents";
import { ComplianceDrafts, publisher as compliancePublisher } from "@hardness/application/compliance";
import { questionnaireWriters } from "@hardness/application/compliance";
import { postmortemWriter } from "@hardness/application/compliance";
import { IncidentJob } from "@hardness/application/compliance";
import { jiraActionsWriter } from "@hardness/application/compliance";
import { ownCalls } from "@hardness/application/agents";
import { Questionnaires } from "@hardness/application/compliance";
import { ReleaseNotes, githubReleaseWriter } from "@hardness/application/compliance";
import { StatusReport } from "@hardness/application/compliance";
import { Planner, ticketOfText } from "@hardness/application/tickets";
import { Vulns } from "@hardness/application/compliance";
import { mergeBreach } from "@hardness/domain/compliance";
import { TaskNotFoundError } from "@hardness/domain/tasks";
import type { Incident } from "@hardness/domain/compliance";
import type { Machine } from "./machine.ts";

export function buildCompliance(m: Machine): Pick<Machine, "incidentSources" | "changeEvidence" | "accessReview" | "incidentJob" | "questionnaires" | "vulns" | "statusReport" | "compliance"> {
  const { config, db, github, engineBudgets, packRuns, backlog, knownRepos } = m;
  /** The manager's drafts (RFC 0008): pages wait for a tap, and an approve writes them to the repository's wiki. The evidence job's one model call is the `change_exceptions` pack through PackRuns. */
  const complianceDrafts = new ComplianceDrafts({ stateDir: config.stateDir });
  // An approve a crash cut short left its draft in `posting`, which nothing takes back: put it back to waiting, as a failed approve would.
  void complianceDrafts.recoverPosting().then(
    (count) => count > 0 && console.log(`compliance: ${count} draft(s) left posting by a restart are back to waiting`),
    (error: unknown) => console.warn("compliance drafts: could not recover the drafts left posting", error),
  );
  const complianceRepos = async (): Promise<string[]> => {
    const slugs = new Set([...config.githubPoll.repos, ...Object.keys(config.repoMap)]);
    for (const path of await knownRepos()) {
      const slug = await originSlugOf(path).catch(() => null);
      if (slug) slugs.add(slug);
    }
    return [...slugs];
  };
  const changeEvidence = new ChangeEvidence({
    github,
    drafts: complianceDrafts,
    explain: async (exceptions) => {
      if (!packRuns) throw new Error("agents are off: no model to explain the exceptions");
      return (await ownCalls(packRuns).run({ pack: "change_exceptions", context: { exceptions } }, INTAKE_CLIENT)).answer;
    },
    repos: complianceRepos,
    vulns: { list: () => vulns.list() },
    stateDir: config.stateDir,
  });
  const accessReview = new AccessReview({
    github,
    drafts: complianceDrafts,
    suggest: async (access) => {
      if (!packRuns) throw new Error("agents are off: no model to suggest the access decisions");
      return (await ownCalls(packRuns).run({ pack: "access_review", context: { access } }, INTAKE_CLIENT)).answer;
    },
    repos: complianceRepos,
    managerWikiRepo: config.managerWikiRepo,
    stateDir: config.stateDir,
  });
  const wiki = sharedWiki(config.stateDir);
  /** Incidents (RFC 0008, wave 5): each source the person configured is asked every 5 minutes; one with no credential or setting is left out. */
  const incidentSources = {
    sentry: config.sentry ? createSentry(config.sentry) : undefined,
    datadog: config.datadog.apiKey ? { port: createDatadog(config.datadog), scope: config.datadog.scope } : undefined,
    get jira() {
      return m.live.has("jira") && m.settings.enabled("jira") ? { port: m.jira.incidents, jql: config.incidents.jiraJql } : undefined;
    },
    get slack() {
      return m.slack.hub.enabled ? (m.slack.hub.incidentSource() ?? undefined) : undefined;
    },
  };
  /** The breach assessment runs when an incident starts and again when it resolves, the answer may change; a failed one is kept on the incident as its error. */
  const assessBreach = breachAssessor({
    decide: async (breach) => {
      if (!packRuns) throw new Error("agents are off: no model to assess the breach");
      return (await ownCalls(packRuns).run({ pack: "breach_assess", context: { breach } }, INTAKE_CLIENT)).answer;
    },
  });
  /** An assessment that finds a regime opens the incident's one breach card, so the clocks are on the board. */
  // The safety screen is built later, in `tickets.ts`, so it is read at call time.
  const screenText = (text: { key: string; title: string; description: string }) => m.ticketScreen.screen(ticketOfText(text), null);
  const breachCard = breachCards({ pipeline: m.pipeline, update: (id, patch) => incidentJob.update(id, patch), screen: screenText });
  const reassess = async (incident: Incident): Promise<Incident> => {
    const assessed = (await incidentJob.update(incident.id, { breach: mergeBreach(incident.breach, await assessBreach(incident), new Date().toISOString()) })) ?? incident;
    return breachCard(assessed);
  };
  /** On resolve, with the fresh assessment, the postmortem pack writes the page and a draft waits for the person. */
  const writePostmortem = postmortemWriter({
    drafts: complianceDrafts,
    write: async (postmortem) => {
      if (!packRuns) throw new Error("agents are off: no model to write the postmortem");
      return (await ownCalls(packRuns).run({ pack: "postmortem", context: { postmortem } }, INTAKE_CLIENT)).answer;
    },
    wikiRepo: config.managerWikiRepo,
    // With no Jira the writer holds the no-token port, and approve would fail on the action items after the wiki page: they stay on the page.
    get jiraProject() {
      return m.live.has("jira") ? config.incidents.jiraProject : null;
    },
  });
  if (config.incidents.jiraProject && !m.live.has("jira")) console.warn("incidents: MACHINE_INCIDENT_JIRA_PROJECT is set but Jira is not configured, so the postmortem action items stay on the page");
  const incidentJob: IncidentJob = new IncidentJob({
    stateDir: config.stateDir,
    sentry: incidentSources.sentry,
    datadog: incidentSources.datadog,
    get jira() {
      return incidentSources.jira;
    },
    get slack() {
      return incidentSources.slack;
    },
    onStarted: async (incident) => void (await reassess(incident)),
    onResolved: async (incident) => void (await reassess(incident)),
    // The job runs the postmortem (right after the resolve, then retried hourly, 3 tries) with the stored, reassessed incident.
    postmortem: { has: async (id) => (await complianceDrafts.get(`postmortem:${id}`)) !== null, run: async (incident) => (await writePostmortem(incident)) !== null },
  });
  const questionnaires = new Questionnaires({
    slack: (workspace) => m.slack.hub.portOf(workspace),
    jira: (site) => m.jira.client(site),
    wiki: wiki,
    drafts: complianceDrafts,
    run: async (questionnaire) => {
      if (!packRuns) throw new Error("agents are off: no model to answer the questionnaire");
      return (await ownCalls(packRuns).run({ pack: "questionnaire", context: { questionnaire } }, INTAKE_CLIENT)).answer;
    },
    repos: complianceRepos,
    defaultRepo: config.managerWikiRepo ?? null,
    stateDir: config.stateDir,
  });
  m.questionnaireJob = questionnaires;
  /** Alerts become cards: the `vuln_triage` pack reads each new one with the repository's policy page. */
  const vulns = new Vulns({
    github,
    wiki,
    triage: async (context) => {
      if (!packRuns) throw new Error("agents are off: no model to triage the alert");
      return (await ownCalls(packRuns).run({ pack: "vuln_triage", context: { vulns: context } }, INTAKE_CLIENT)).answer;
    },
    pipeline: m.pipeline,
    stateOf: (cardId) =>
      m.pipeline.get(cardId).then(
        (task) => task.state,
        (error: unknown) => {
          if (error instanceof TaskNotFoundError) return null;
          throw error;
        },
      ),
    comment: async (cardId, text, once) => {
      const body = { body: text, author: "machine", name: "Luna", kind: "status" };
      await new Planner(m.ticketStores.planner).comment(cardId, body, { key: once, sent: body });
    },
    screen: screenText,
    repos: complianceRepos,
    repoPathOf: async (slug) => {
      for (const path of await knownRepos()) if ((await originSlugOf(path).catch(() => null)) === slug) return path;
      return null;
    },
    stateDir: config.stateDir,
  });
  /** Release notes, on demand: the `release_notes` pack drafts them, and an approve sets the body of the release. */
  const releaseNotes = new ReleaseNotes({
    github,
    drafts: complianceDrafts,
    write: async (context) => {
      if (!packRuns) throw new Error("agents are off: no model to write the release notes");
      return (await ownCalls(packRuns).run({ pack: "release_notes", context: { release: context } }, INTAKE_CLIENT)).answer;
    },
  });
  /** The weekly status for leadership (RFC 0008, wave 7): the previous week's facts, read in-process, go through `capacity_check` and `status_report`; the page waits as a draft. Built whenever the home wiki is set, so the route works with the weekly job off. */
  const statusReport = config.managerWikiRepo
    ? new StatusReport({
        drafts: complianceDrafts,
        tasks: () => m.pipeline.list(),
        metrics: async (since, until) => computeMetrics(db, { since, until, slots: m.pipeline.slots, budget: { ...m.pipeline.budget, spentTodayUsd: await m.pipeline.spentTodayUsd() } }),
        github,
        incidents: incidentJob,
        vulns,
        backlog,
        // Each engine's monthly budget left (null with no cap), and the hours the tasks now paused on a rate limit have waited, on the engine of the stage they resume at.
        headroom: async () => {
          const standings = await engineBudgets.standings();
          const paused = (await m.pipeline.list()).filter((t) => t.state === "paused_rate_limit");
          return [...standings].map(([engine, s]) => ({
            engine,
            budgetLeftUsd: s.budgetUsd === null ? null : Math.max(0, Math.round((s.budgetUsd - s.spentThisMonthUsd) * 100) / 100),
            rateLimitedHours: Math.round(paused.filter((t) => (t.stages as Record<string, string | undefined>)[t.resumeTo ?? "implementing"] === engine).reduce((sum, t) => sum + (t.stateSince ? Date.now() - t.stateSince.getTime() : 0), 0) / 360_000) / 10,
          }));
        },
        assess: async (capacity) => {
          if (!packRuns) throw new Error("agents are off: no model to check the capacity");
          return (await ownCalls(packRuns).run({ pack: "capacity_check", context: { capacity } }, INTAKE_CLIENT)).answer;
        },
        write: async (status) => {
          if (!packRuns) throw new Error("agents are off: no model to write the status report");
          return (await ownCalls(packRuns).run({ pack: "status_report", context: { status } }, INTAKE_CLIENT)).answer;
        },
        repos: complianceRepos,
        wikiRepo: config.managerWikiRepo,
        // The post goes out as the person, with the Slack user token: with none, approve would fail on it, so the report is wiki only.
        slackChannel: () => m.slack.hub.statusReport(),
        day: config.statusReport.day,
        stateDir: config.stateDir,
      })
    : null;
  const compliance = { questionnaires, drafts: complianceDrafts, publisher: compliancePublisher({ drafts: complianceDrafts, wiki, handlers: { access_slices: accessSlicesWriter({ wiki, stateDir: config.stateDir }), jira_actions: jiraActionsWriter({ jira: (site) => m.jira.actionItems(site), stateDir: config.stateDir }), github_release: githubReleaseWriter(github), ...questionnaireWriters({ wiki, sender: (workspace) => m.slack.hub.doorOf(workspace), jira: (site) => m.jira.client(site), stateDir: config.stateDir }) } }), evidence: changeEvidence, access: accessReview, repos: complianceRepos, incidents: incidentJob, vulns, releaseNotes, ...(statusReport ? { status: statusReport } : {}) };
  return { incidentSources, changeEvidence, accessReview, incidentJob, questionnaires, vulns, statusReport, compliance };
}
