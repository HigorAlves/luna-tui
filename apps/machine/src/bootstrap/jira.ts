// The Jira area over the machine's parts. Built right after the pipeline, whose events its sync answers; what is built later is read as it is called.
import { readdir } from "node:fs/promises";

import { toTask } from "@hardness/adapters/http";
import { answerKeep } from "@hardness/adapters/fs";
import { createJira } from "@hardness/adapters/jira";
import { intakeCheckouts } from "@hardness/application/jira";
import type { JiraCredential } from "@hardness/application/jira";
import { keptClassifier, keptSends } from "@hardness/application/jira";
import { mainSecret } from "@hardness/application/projects";
import { GIT } from "@hardness/application/shared";
import { Container } from "../container.ts";
import { createJiraTriager } from "@hardness/application/jira";
import { JiraSettings } from "@hardness/contracts";
import type { TaskRow } from "@hardness/domain/tasks";
import { type JiraArea, jiraArea } from "./areas/jira.ts";
import { later } from "./later.ts";
import type { Machine } from "./machine.ts";

/** Every Jira credential there is, the environment's included. */
export const jiraCredentials = (m: Pick<Machine, "serviceCredentials">): JiraCredential[] =>
  m.serviceCredentials.active("jira").flatMap((c) => (c.site && c.email ? [{ id: c.id, site: c.site, email: c.email, token: mainSecret(c)!, cloudId: c.cloudId, tokenExpiresAt: c.expiresAt }] : []));

export function buildJira(m: Machine): JiraArea {
  const { config, policies, agentDeps, bus } = m;
  const publish = (task: TaskRow): void =>
    void Promise.all([m.slaClocks.for(task), m.pipeline.glance(task.id), m.pipeline.taskUsage(task.id)])
      .then(([sla, glance, usage]) => bus.publish({ type: "task.updated", task: toTask(task, usage, sla, glance, m.pipeline.budgetOf(task)), seq: Number(task.seq) }))
      .catch((error: unknown) => console.error("could not publish task update", error));
  const known = (id: string) => m.serviceCredentials.active("jira").find((c) => c.id === id);
  return jiraArea({
    credentials: { list: () => jiraCredentials(m) },
    settings: {
      jira: () => ({ enabled: config.jiraEnabled && m.settings.enabled("jira"), values: JiraSettings.parse(m.settings.get("jira").values) }),
      ticketsEnabled: () => config.jiraEnabled && m.settings.enabled("tickets"),
    },
    sends: keptSends(m.idempotency),
    pipeline: m.pipeline,
    policies,
    repos: {
      // The repo map, the immediate children of the repos dir, and the repos of existing tasks; intake looks at those whose settings ask for one.
      checkouts: async () => intakeCheckouts({ repoMap: Object.values(config.repoMap), reposDir: config.reposDir, taskPaths: (await m.pipeline.list()).flatMap((task) => (task.repoPath ? [task.repoPath] : [])), scanned: await m.repoMap.checkouts().catch(() => []), readdir }),
      repoOf: (repoPath) => m.repoAddressOf(repoPath),
      active: (repoPath) => m.repoActive(repoPath),
      resolve: (repo) => m.checkoutOf(repo),
      projectRepoOf: async (projectId) => {
        const row = (await m.projectDirectory.rows()).find((r) => r.id === projectId);
        return typeof row?.repo === "string" ? row.repo : null;
      },
    },
    publish: { task: publish, changed: (site) => bus.publish({ type: "jira.changed", site }) },
    intake: {
      triager: agentDeps ? createJiraTriager({ ...agentDeps, git: Container.get(GIT) }) : null,
      classifier: keptClassifier({ classify: async (issue, options) => (m.classifier ? m.classifier.classify(issue, options) : null) }, answerKeep(config.stateDir, "triage_signals")),
      tickets: later(() => m.ticketMachine),
      questionnaires: later(() => m.questionnaires),
    },
    ticketEvents: later(() => m.ticketEvents),
    boardUrl: `http://${config.host}:${config.port}`,
    // What a call said of a credential: nothing is kept of one that was replaced meanwhile (`noteIdentity`, `note`).
    noted: (id, what) => {
      const credential = known(id);
      if (!credential) return;
      const kept = "identity" in what ? m.serviceCredentials.noteIdentity(credential, what.identity) : m.serviceCredentials.note(credential, { problem: what.problem });
      kept.catch((error: unknown) => console.error("jira: what a call said of a credential was not kept", error));
    },
    connect: (c) => createJira({ site: /^https:/i.test(c.site) ? c.site : `https://${c.site}`, email: c.email, token: c.token, cloudId: c.cloudId, ...(m.seams.fetch ? { fetch: m.seams.fetch } : {}) }),
  });
}
