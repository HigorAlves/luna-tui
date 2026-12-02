// What keeps the machine from doing its job, said once for `GET /health`: the compose healthcheck, `docker compose up --wait` and
// `make doctor` all read it. A machine started without these still serves the board, then fails every card at its first push or commit
// with a git error that points at the card, so it is told here, at the start.

export interface Readiness {
  /** Where the GitHub account to use first comes from, for the API and for git, which the machine answers with it; null when there is none. */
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
  if (state.github === null) {
    problems.push("no GitHub account, so git can push no card and no PR can be opened: start the machine with `pnpm start`, which passes GH_TOKEN (a bare `docker compose up` passes neither the token nor the git identity), or store one (POST /settings/credentials)");
  }
  if (state.githubUndecided) problems.push("the github settings area is undecided, so no PR is polled and no issue is taken in: start the machine with GH_TOKEN, or turn it on (PATCH /settings/github with If-Match: 0)");
  if (!state.identity) {
    problems.push("git has no identity: LUNA_GIT_NAME and LUNA_GIT_EMAIL were not passed to the machine, so no card can commit. Start it with `pnpm start`, or set both");
  }
  if (state.stubReason) problems.push(`every stage is a stub: ${state.stubReason}`);
  return problems;
}
