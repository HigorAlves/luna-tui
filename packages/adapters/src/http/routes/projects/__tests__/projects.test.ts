// The projects routes as the app mounts them, every answer held to the document.
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import { memorySendOnce } from "@hardness/application/ops";
import { ProjectDirectory } from "@hardness/application/projects";
import { Planner } from "@hardness/application/tickets";
import { ProjectSettings, memoryProjectSettings } from "@hardness/application/projects";
import { Projects } from "@hardness/application/projects";
import { areaApp } from "@hardness/testing/area-app";
import { FakePlannerStore } from "@hardness/testing/planner-fakes";
import { projectsErrors, projectsRoutes } from "../projects.routes.ts";
import { diskGit } from "@hardness/testing/disk-git";

const dirs: string[] = [];
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function app(clone?: (repo: string) => Promise<void>) {
  const dir = mkdtempSync(join(tmpdir(), "projects-http-"));
  dirs.push(dir);
  writeFileSync(join(dir, "luna.yaml"), "policy: { qa: none }\n");
  const paths: Record<string, string> = { "github.com/acme/app": dir };
  const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings(), addressOf: async (path) => (path === dir ? "github.com/acme/app" : null), warn: () => {} });
  const secrets = new Map<string, string>();
  const sent: unknown[] = [];
  const planner = new Planner(new FakePlannerStore());
  const projects = new Projects({
    planner,
    directory: new ProjectDirectory(planner),
    settings,
    machinePolicy: null,
    checkouts: async () => [{ repo: "github.com/acme/app", path: dir }],
    checkoutOf: async (repo) => paths[repo] ?? null,
    ...(clone ? { clone } : {}),
    remembered: async () => [],
    secrets: { names: async () => [...secrets.keys()], put: async (_k, name, value) => void secrets.set(name, value), remove: async (_k, name) => void secrets.delete(name) },
    tell: (message) => void sent.push(message),
  });
  return { ...areaApp({ routes: projectsRoutes(projects, memorySendOnce()), onError: projectsErrors }), dir, secrets, sent };
}

describe("the projects routes", () => {
  it("list the projects, with no host path in any answer", async () => {
    const a = app();
    const listed = await a.get("/projects");
    expect(listed).toMatchObject({ status: 200, body: { projects: [{ repo: "github.com/acme/app", slug: "acme/app", settings: { source: "imported", rev: 1 } }] } });
    const id = listed.body.projects[0].id as string;
    expect((await a.get(`/projects/${id}`)).status).toBe(200);
    const settings = await a.get(`/projects/${id}/settings`);
    expect(settings).toMatchObject({ status: 200, body: { rev: 1, source: "imported", values: { policy: { qa: "none" } } } });
    expect(JSON.stringify([listed.body, settings.body])).not.toContain(a.dir);
  });

  it("make a project for owner/name, and want an Idempotency-Key", async () => {
    const a = app();
    expect((await a.send("POST", "/projects", { repo: "acme/new" })).status).toBe(428);
    expect(await a.send("POST", "/projects", { repo: "acme/new" }, { "idempotency-key": "k1" })).toMatchObject({ status: 201, body: { repo: "github.com/acme/new", problems: [{ code: "no_checkout" }] } });
    expect((await a.send("POST", "/projects", { repo: "not a repo" }, { "idempotency-key": "k2" })).status).toBe(400);
  });

  it("replay a POST under its Idempotency-Key: a retry is not a second clone, and another body under the key is refused", async () => {
    const cloned: string[] = [];
    const a = app(async (repo) => void cloned.push(repo));
    const first = await a.send("POST", "/projects", { repo: "acme/new", clone: true }, { "idempotency-key": "k1" });
    const again = await a.send("POST", "/projects", { repo: "acme/new", clone: true }, { "idempotency-key": "k1" });
    expect([first.status, again.status]).toEqual([201, 201]);
    expect(again.body).toEqual(first.body);
    expect(cloned).toEqual(["github.com/acme/new"]);
    expect((await a.send("POST", "/projects", { repo: "acme/other", clone: true }, { "idempotency-key": "k1" })).status).toBe(409);
  });

  it("free the key of a POST that was refused before it did anything", async () => {
    const a = app();
    expect((await a.send("POST", "/projects", { repo: "acme/.." }, { "idempotency-key": "k9" })).status).toBe(400);
    expect((await a.send("POST", "/projects", { repo: "acme/fine" }, { "idempotency-key": "k9" })).status).toBe(201);
  });

  it("patch the settings at their rev: 428 without it, 409 stale_rev with current, 422 invalid with every issue", async () => {
    const a = app();
    const id = (await a.get("/projects")).body.projects[0].id as string;
    expect((await a.send("PATCH", `/projects/${id}/settings`, { policy: { qa: "web" } })).status).toBe(428);
    expect(await a.send("PATCH", `/projects/${id}/settings`, { policy: { qa: "web" } }, { "if-match": "1" })).toMatchObject({ status: 200, body: { rev: 2, source: "person", values: { policy: { qa: "web" } } } });
    expect(await a.send("PATCH", `/projects/${id}/settings`, { policy: { qa: "none" } }, { "if-match": "1" })).toMatchObject({ status: 409, body: { error: "stale_rev", current: { rev: 2 } } });
    expect(await a.send("PATCH", `/projects/${id}/settings`, { policy: { qa: "sometimes" }, nope: true }, { "if-match": "2" })).toMatchObject({ status: 422, body: { error: "invalid", issues: [{ path: ["policy", "qa"] }, { path: ["nope"], message: "not a settings key" }] } });
    expect(a.sent).toContainEqual({ type: "project.changed", id });
  });

  it("check, import and reset; import says no_file when the checkout has none", async () => {
    const a = app();
    const id = (await a.get("/projects")).body.projects[0].id as string;
    expect(await a.send("POST", `/projects/${id}/settings/check`, { values: { policy: { qa: "nope" } } })).toMatchObject({ status: 200, body: { ok: false, issues: [{ path: ["policy", "qa"] }] } });
    expect(await a.send("POST", `/projects/${id}/settings/reset`)).toMatchObject({ status: 200, body: { values: {}, rev: 2 } });
    expect(await a.send("POST", `/projects/${id}/settings/import`)).toMatchObject({ status: 200, body: { source: "imported", values: { policy: { qa: "none" } } } });
    rmSync(join(a.dir, "luna.yaml"));
    expect(await a.send("POST", `/projects/${id}/settings/import`)).toMatchObject({ status: 404, body: { error: "no_file" } });
  });

  it("take a secret write-only, and never answer its value", async () => {
    const a = app();
    const id = (await a.get("/projects")).body.projects[0].id as string;
    const value = ["tok", "en-", "0123456789"].join("");
    expect((await a.send("PUT", `/projects/${id}/secrets/NPM_TOKEN`, { value })).status).toBe(204);
    expect(a.secrets.get("NPM_TOKEN")).toBe(value);
    const settings = await a.get(`/projects/${id}/settings`);
    expect(settings.body.secrets).toEqual([{ name: "NPM_TOKEN", set: true }]);
    expect(JSON.stringify(settings.body)).not.toContain(value);
    expect((await a.send("PUT", `/projects/${id}/secrets/NPM_TOKEN`, { value: "short" })).status).toBe(400);
    expect((await a.send("DELETE", `/projects/${id}/secrets/NPM_TOKEN`)).status).toBe(204);
    expect((await a.get(`/projects/${id}/settings`)).body.secrets).toEqual([]);
    expect((await a.get("/projects/11111111-1111-4111-8111-111111111111")).status).toBe(404);
  });

  it("edit the project's fields at its rev, 409 stale_rev with current", async () => {
    const a = app();
    const p = (await a.get("/projects")).body.projects[0];
    expect((await a.send("PATCH", `/projects/${p.id}`, { name: "App" })).status).toBe(428);
    expect(await a.send("PATCH", `/projects/${p.id}`, { name: "App", client: { mode: "plan" } }, { "if-match": String(p.rev) })).toMatchObject({ status: 200, body: { name: "App", client: { mode: "plan" } } });
    expect(await a.send("PATCH", `/projects/${p.id}`, { name: "Again" }, { "if-match": String(p.rev) })).toMatchObject({ status: 409, body: { error: "stale_rev", current: { name: "App" } } });
  });
});
