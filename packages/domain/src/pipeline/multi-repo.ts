// One ticket worked across several repositories: the split's children each name their repository, and the origin's
// Jira issue follows all the parts as one. Pure.
import type { SplitChild } from "@hardness/contracts";

/** The candidate a child's `repo` names, in the candidate's own spelling; null when it names none or one that is not a candidate. */
export function childRepoOf(child: Pick<SplitChild, "repo">, candidates: readonly string[]): string | null {
  if (!child.repo) return null;
  const wanted = child.repo.toLowerCase();
  return candidates.find((c) => c.toLowerCase() === wanted) ?? null;
}

/** The one other repository a plan is entirely for: every step reaches it (a title `gatherapi: …` or a file under `gatherapi/`) and none stays
 *  in the card's own (a step that names no repository counts as the card's own). The card moves there instead of being split. Null otherwise. */
export function planOnlyIn(steps: readonly PlanStepFiles[], candidates: readonly string[], own: string | null): string | null {
  if (candidates.length < 2 || !own || steps.length === 0) return null;
  const shortOf = (slug: string) => (slug.split("/").at(-1) ?? slug).toLowerCase();
  const others = candidates.filter((c) => shortOf(c) !== shortOf(own));
  const reachOf = (step: PlanStepFiles): string | null => {
    const head = (step.title ?? step.description ?? "").trim().toLowerCase().replace(/^`/, "");
    const files = [...(step.touchpoints ?? []), ...(step.files ?? [])].map((f) => f.replace(/^(\.\/)+/, "").toLowerCase());
    return others.find((o) => head.startsWith(`${shortOf(o)}:`) || head.startsWith(`${shortOf(o)}\`:`) || (files.length > 0 && files.every((f) => f.startsWith(`${shortOf(o)}/`)))) ?? null;
  };
  const reached = steps.map(reachOf);
  if (reached.some((r) => r === null)) return null;
  const distinct = [...new Set(reached)];
  return distinct.length === 1 ? distinct[0]! : null;
}

/** Each candidate's top-level folders, by `owner/name`. */
export type RepoFolders = Readonly<Record<string, readonly string[]>>;

const shortName = (slug: string) => (slug.split("/").at(-1) ?? slug).toLowerCase();

/** The one candidate these files are in: a file starts with the candidate's name (`gatherapi/…`) or with a top-level folder only that
 *  candidate has (`src/…` in gatherapp, when gatherapi has no `src`). A file that names no candidate (`tests/…` in both) does not count.
 *  Null when no file names a candidate, or the files name more than one. */
export function repoOfFiles(files: readonly string[], candidates: readonly string[], folders: RepoFolders = {}): string | null {
  if (files.length === 0) return null;
  const top = (f: string) => f.replace(/^(\.\/)+/, "").split("/")[0]!.toLowerCase();
  const ownersOf = (head: string): string[] => {
    const byName = candidates.filter((c) => shortName(c) === head);
    if (byName.length > 0) return byName;
    return candidates.filter((c) => (folders[c] ?? []).some((d) => d.toLowerCase() === head));
  };
  const named = files.map((f) => (f.includes("/") ? ownersOf(top(f)) : [])).filter((o) => o.length === 1);
  const distinct = [...new Set(named.map((o) => o[0]!))];
  return distinct.length === 1 ? distinct[0]! : null;
}

/** A split across repositories whose parts name no `repo`: each such part gets the candidate its files are in (`gatherapi/routes/…` in
 *  gatherapi, `src/…` in the one repository with a `src` folder), else the card's own repository, so no part lands in the wrong checkout. A
 *  part that names one keeps it; a split over one repository is left as it is. */
export function inferChildRepos<T extends Pick<SplitChild, "repo" | "files_hint">>(children: readonly T[], candidates: readonly string[], own: string | null, folders: RepoFolders = {}): T[] {
  if (candidates.length < 2) return [...children];
  return children.map((c) => {
    if (c.repo) return c;
    const repo = repoOfFiles(c.files_hint, candidates, folders) ?? own ?? undefined;
    return repo ? { ...c, repo } : c;
  });
}

/** What is wrong with the children's repositories. The issue never repeats the model's words: they go back to the model and to a person.
 *  With `folders` (the decomposer's rounds), every part of a split over several repositories must name its repository or have files in
 *  exactly one, and a part's files must not all be in another repository than the one it names (GATHERAPP-6). */
export function validateChildRepos(children: readonly Pick<SplitChild, "repo" | "files_hint">[], candidates: readonly string[], folders?: RepoFolders): string[] {
  return children.flatMap((c, i) => {
    const named = childRepoOf(c, candidates);
    if (c.repo && named === null) return [`child ${i + 1} names a repository that is not one of this ticket's repositories`];
    if (!folders || candidates.length < 2) return [];
    const byFiles = repoOfFiles(c.files_hint ?? [], candidates, folders);
    if (!named) return byFiles ? [] : [`part ${i + 1} names no repository`];
    return byFiles && byFiles !== named ? [`part ${i + 1} names ${named}, but its files are in ${byFiles}`] : [];
  });
}

/** What a repository is built with, from its root: the manifests there and the main frameworks they name, for a planner that must tell a
 *  backend from a frontend. Empty when nothing is known. */
export function repoKindOf(root: { files: readonly string[]; packageJson?: string | null; python?: string | null }): string {
  const files = new Set(root.files.map((f) => f.toLowerCase()));
  const NODE = ["next", "react", "vue", "svelte", "@angular/core", "express", "fastify", "@nestjs/core", "hono"];
  const PYTHON = ["django", "flask", "fastapi", "sqlalchemy", "celery"];
  if (files.has("package.json")) {
    let deps: string[] = [];
    try {
      const p = JSON.parse(root.packageJson ?? "") as { dependencies?: Record<string, string>; devDependencies?: Record<string, string> };
      deps = Object.keys({ ...p.dependencies, ...p.devDependencies });
    } catch {
      deps = [];
    }
    const found = NODE.filter((n) => deps.includes(n));
    return found.length ? `Node: ${found.join(", ")}` : "Node";
  }
  if (["pyproject.toml", "requirements.txt", "setup.py", "pipfile"].some((f) => files.has(f))) {
    const text = (root.python ?? "").toLowerCase();
    const found = PYTHON.filter((n) => new RegExp(`(^|[\\s"'\\[])${n}\\b`, "m").test(text));
    return found.length ? `Python: ${found.join(", ")}` : "Python";
  }
  if (files.has("go.mod")) return "Go";
  if (files.has("cargo.toml")) return "Rust";
  if (files.has("gemfile")) return "Ruby";
  if (files.has("pom.xml") || files.has("build.gradle") || files.has("build.gradle.kts")) return "JVM";
  if ([...files].some((f) => f.endsWith(".csproj") || f.endsWith(".sln"))) return ".NET";
  if (files.has("package.swift")) return "Swift";
  return "";
}

/** A plan step as far as this check reads it: its title or description, and the files it names. */
export interface PlanStepFiles {
  title?: string;
  description?: string;
  touchpoints?: readonly string[];
  files?: readonly string[];
}

/** The ticket's repositories one plan reaches, its own first in the candidates' order, when it reaches another one; else none.
 *  A planner can write one plan for two repositories (a step titled `gatherapi: …`, or a file under `gatherapi/`) instead of
 *  naming them in `repos`: a card works in its own checkout only, so such a plan must be cut into one part per repository. */
export function reposPlanReaches(steps: readonly PlanStepFiles[], candidates: readonly string[], own: string | null): string[] {
  if (candidates.length < 2 || !own) return [];
  const shortOf = (slug: string) => (slug.split("/").at(-1) ?? slug).toLowerCase();
  const ownShort = shortOf(own);
  const others = candidates.filter((c) => shortOf(c) !== ownShort);
  const reached = others.filter((other) => {
    const name = shortOf(other);
    return steps.some((step) => {
      const head = (step.title ?? step.description ?? "").trim().toLowerCase().replace(/^`/, "");
      const files = [...(step.touchpoints ?? []), ...(step.files ?? [])].map((f) => f.replace(/^(\.\/)+/, "").toLowerCase());
      return head.startsWith(`${name}:`) || head.startsWith(`${name}\`:`) || files.some((f) => f.startsWith(`${name}/`));
    });
  });
  if (reached.length === 0) return [];
  return candidates.filter((c) => shortOf(c) === ownShort || reached.includes(c));
}

export interface UmbrellaPart {
  state: string;
  /** The part's PR: none yet, open, or merged. */
  pr: "none" | "open" | "merged";
  /** The part waits on a person (an escalation or a gate). */
  waiting: boolean;
}

export type UmbrellaState = "in_progress" | "in_review" | "done" | "blocked";

/** Where the whole ticket is, from its parts: null until a part starts. Done only when every part merged. */
export function umbrellaState(parts: readonly UmbrellaPart[]): UmbrellaState | null {
  if (parts.length === 0 || parts.every((p) => p.state === "draft")) return null;
  if (parts.every((p) => p.pr === "merged")) return "done";
  if (parts.some((p) => p.waiting)) return "blocked";
  if (parts.every((p) => p.pr !== "none")) return "in_review";
  return "in_progress";
}
