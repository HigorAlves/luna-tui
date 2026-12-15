import { describe, expect, it } from "vitest";

import { candidateRepos } from "../candidate-repos.ts";

const link = (key: string) => ({ key, url: `https://acme.atlassian.net/browse/${key}`, issueType: null, status: null, priority: null, dueAt: null, syncedAt: null, blocked: null });

describe("candidateRepos", () => {
  const deps = {
    reposOf: async (site: string, project: string) => (site === "acme.atlassian.net" && project === "ORCH" ? ["github.com/acme/app", "github.com/acme/backend"] : ["github.com/acme/solo"]),
    checkoutOf: async (repo: string) => (repo.endsWith("/app") ? "/dev/app" : null),
    folders: async (path: string) => (path === "/dev/app" ? ["src", "web"] : []),
    kind: async (path: string) => (path === "/dev/app" ? "Node: next" : ""),
  };

  it("lists every repository of the issue's Jira project, with its checkout and top-level folders", async () => {
    expect(await candidateRepos(deps)({ jira: link("ORCH-12") })).toEqual([
      { slug: "acme/app", path: "/dev/app", folders: ["src", "web"], kind: "Node: next" },
      { slug: "acme/backend", path: null, folders: [], kind: "" },
    ]);
  });

  it("leaves the stack empty when it cannot be read", async () => {
    const [app] = await candidateRepos({ ...deps, kind: async () => Promise.reject(new Error("EACCES")) })({ jira: link("ORCH-12") });
    expect(app).toMatchObject({ slug: "acme/app", kind: "" });
  });

  it("is empty for a card with no Jira issue, or a project with one repository", async () => {
    expect(await candidateRepos(deps)({ jira: null })).toEqual([]);
    expect(await candidateRepos(deps)({ jira: link("SOLO-1") })).toEqual([]);
  });
});
