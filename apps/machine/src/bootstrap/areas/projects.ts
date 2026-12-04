// Projects (RFC 0015, B9): every repository the machine knows, its settings and its secrets, over the policy store's settings and the planner's projects.
import { machineProjectSecrets, projectSecretFiles } from "@hardness/adapters/credentials";
import { projectsErrors, projectsRoutes } from "@hardness/adapters/http";
import { keptSendOnce } from "@hardness/application/ops";
import { moveJiraRepo } from "@hardness/application/jira";
import { Planner } from "@hardness/application/tickets";
import { Projects } from "@hardness/application/projects";
import { homedir } from "node:os";
import type { AreaFactory } from "./index.ts";

export const projectsArea: AreaFactory = (m) => {
  const files = projectSecretFiles(m.config.credentialsDir);
  const store = machineProjectSecrets(m.config.credentialsDir, (repoPath) => m.policies.settings.keyOf(repoPath), homedir());
  const projects = new Projects({
    // The planner's entities reach the stream through its change feed.
    planner: new Planner(m.ticketStores.planner),
    directory: m.projectDirectory,
    settings: m.policies.settings,
    machinePolicy: m.config.sandboxPolicy,
    checkouts: () => m.addressedRepos(),
    checkoutOf: (repo) => m.checkoutOf(repo),
    remembered: () => m.repoMap.remembered(),
    clone: async (repo) => {
      const { slug, dest } = await m.prDesk.cloneByName(repo);
      await m.pulls.clone(slug, dest);
    },
    // The owner's old secret files of a checkout are imported the first time its names are read.
    secrets: { names: (key, path) => (path ? store.names(path) : files.names(key)), put: (key, name, value) => files.put(key, name, value), remove: (key, name) => files.remove(key, name) },
    // A person's edit of a repository's Jira lands on what an entry of settings/jira that waits for it says.
    absorbJira: async (key) => void (await moveJiraRepo({ port: m.settings.port("jira"), settings: m.policies.settings, checkoutOf: (repo) => m.checkoutOf(repo) }, key, { force: true })),
    tell: (message) => m.bus.publish(message),
  });
  return { id: "projects", routes: projectsRoutes(projects, keptSendOnce(m.idempotency)), onError: projectsErrors };
};
