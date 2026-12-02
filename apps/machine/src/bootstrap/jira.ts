// The Jira area over the machine's parts. Built right after the pipeline, whose events its sync answers; what is built later is read as it is called.
import { toTask } from "../adapters/http/serialize.ts";
import { createJira } from "../adapters/jira/rest.ts";
import { intakeCandidates } from "../application/jira-intake.ts";
import type { JiraCredential } from "../application/jira-sites.ts";
import { keptSends } from "../application/jira-sends-kept.ts";
import { mainSecret } from "../application/service-credentials.ts";
import { createJiraTriager } from "../application/stages/jira-intake-runner.ts";
import { JiraSettings } from "@hardness/contracts";
import type { TaskRow } from "../domain/task.ts";
import { type JiraArea, jiraArea } from "./areas/jira.ts";
import { later } from "./later.ts";
import type { Machine } from "./machine.ts";

/** Every Jira credential there is, the environment's included. */
export const jiraCredentials = (m: Pick<Machine, "serviceCredentials">): JiraCredential[] =>
  m.serviceCredentials.active("jira").flatMap((c) => (c.site && c.email ? [{ id: c.id, site: c.site, email: c.email, token: mainSecret(c)!, cloudId: c.cloudId, tokenExpiresAt: c.expiresAt }] : []));

export function buildJira(m: Machine): JiraArea {
  const { config, policies, repoMap, agentDeps, bus } = m;
  const publish = (task: TaskRow): void =>
    void Promise.all([m.slaClocks.for(task), m.pipeline.glance(task.id), m.pipeline.taskUsage(task.id)]).then(
      ([sla, glance, usage]) => bus.publish({ type: "task.updated", task: toTask(task, usage, sla, glance, m.pipeline.budgetOf(task)), seq: Number(task.seq) }),
      (error: unknown) => console.error("could not publish task update", error),
    );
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
      // The projects whose settings ask for a Jira intake: every checkout the machine knows (the repo map, its links, the repos dir) and the repos of existing tasks.
      checkouts: async () => {
        const paths = [...(await repoMap.checkouts())];
        for (const task of await m.pipeline.list()) if (task.repoPath) paths.push(task.repoPath);
        return intakeCandidates(paths, async (repoPath) => (await m.jira.mapping.for(repoPath)).jira?.intake ?? null);
      },
      repoOf: (repoPath) => m.repoAddressOf(repoPath),
      resolve: (repo) => m.checkoutOf(repo),
    },
    publish: { task: publish, changed: (site) => bus.publish({ type: "jira.changed", site }) },
    intake: {
      triager: agentDeps ? createJiraTriager(agentDeps) : null,
      classifier: { classify: async (issue, options) => (m.classifier ? m.classifier.classify(issue, options) : null) },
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
