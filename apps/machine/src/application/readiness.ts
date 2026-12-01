// What keeps the machine from doing its job, said once for `GET /health`: the compose healthcheck, `docker compose up --wait` and
// `make doctor` all read it. A machine started without these still serves the board, then fails every card at its first push or commit
// with a git error that points at the card, so it is told here, at the start.

export interface Readiness {
  /** What git pushes with (`GH_TOKEN` / `GITHUB_TOKEN` of the machine's environment); null when it has none. */
  gitToken: string | null;
  /** Where the credential of the GitHub API comes from; null when there is none. */
  github: "store" | "env" | "file" | null;
  /** No GitHub credential was there at a boot, so nobody has decided whether the GitHub loops run. */
  githubUndecided: boolean;
  /** `user.name` and `user.email` as git resolves them in the machine; null when either is unset. */
  identity: { name: string; email: string } | null;
  /** Why every stage is a stub (no Claude credential, no runner image, no egress image); null when stages are real, or when agents are off on purpose (`MACHINE_AGENTS=off`). */
  stubReason: string | null;
}

export function readinessProblems(state: Readiness): string[] {
  const problems: string[] = [];
  if (!state.gitToken) {
    problems.push("no GitHub token: GH_TOKEN is empty in the machine, so git can push no card. Start it with `pnpm start` (a bare `docker compose up` passes neither the token nor the git identity)");
  }
  if (state.github === null) problems.push("no GitHub credential for the API, so no card can open a PR: set GH_TOKEN, or store one (POST /settings/credentials)");
  if (state.githubUndecided) problems.push("the github settings area is undecided, so no PR is polled and no issue is taken in: start the machine with GH_TOKEN, or turn it on (PATCH /settings/github with If-Match: 0)");
  if (!state.identity) {
    problems.push("git has no identity: LUNA_GIT_NAME and LUNA_GIT_EMAIL were not passed to the machine, so no card can commit. Start it with `pnpm start`, or set both");
  }
  if (state.stubReason) problems.push(`every stage is a stub: ${state.stubReason}`);
  return problems;
}

/** What a person should know of a machine that does its job: shown on `GET /health` beside either answer, never a reason for a 503. */
export function readinessNotes({ gitToken, apiToken }: { gitToken: string | null; apiToken: string | null }): string[] {
  // Two tokens may still be one account: only that they differ is known.
  return gitToken && apiToken && gitToken !== apiToken ? ["git pushes with GH_TOKEN and the GitHub API is called with the stored credential: they hold different tokens, so they may be two accounts"] : [];
}
