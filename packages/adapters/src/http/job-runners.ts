// What each kind of job runs: the synchronous route of the same name, called in the process. So a job refuses and answers exactly what its route does,
// and there is one of each until B8 takes the routes away.
import { type ComplianceDraft, DesignSpecRunInput, A11yRunInput, EconomyRepoInput, type JobKind } from "@hardness/contracts";
import { HTTPException } from "hono/http-exception";
import { ZodError, type ZodType, z } from "zod";

import { JobRefused, type JobRunner } from "@hardness/application/ops";
import { type RepoRefs, parseSlug } from "@hardness/application/projects";
import { type DesignRoutes, designRoutes } from "./design.ts";
import { createOpenApiRouter } from "./openapi/router.ts";
import { AccessRunInput, EvidenceRunInput, ReleaseNotesRunInput, StatusRunInput } from "./routes/compliance/compliance.openapi.ts";
import { complianceRoutes } from "./routes/compliance/compliance.routes.ts";
import { economyRoutes } from "./routes/economy/economy.routes.ts";
import { BadRequest, type RouteDeps, fail } from "./routes/kit.ts";

export interface JobRunnersDeps {
  design: DesignRoutes;
  compliance?: RouteDeps["compliance"];
  economy?: RouteDeps["economy"];
  refs: Pick<RepoRefs, "pathOf">;
}

type Input = Record<string, unknown>;

export function jobRunners({ design, compliance, economy, refs }: JobRunnersDeps): Partial<Record<JobKind, JobRunner>> {
  const inner = createOpenApiRouter();
  inner.onError((error, c) => {
    if (error instanceof ZodError) return fail(c, 400, "invalid_request", z.prettifyError(error));
    if (error instanceof BadRequest || error instanceof HTTPException) return fail(c, 400, "invalid_request", error.message);
    return fail(c, 500, "job_failed", error.message);
  });
  inner.route("/", designRoutes(design));
  // Each reads its own part of the routes' dependencies, and nothing else.
  inner.route("/", complianceRoutes({ compliance } as RouteDeps));
  inner.route("/", economyRoutes({ economy } as RouteDeps));

  const runner = (path: string, schema: ZodType, bodyOf: (input: Input) => Promise<Input>): JobRunner => ({
    check: async (input) => void schema.parse(await bodyOf(input)),
    async run(input, signal) {
      const response = await inner.request(path, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(await bodyOf(input)), signal });
      const answer = (await response.json()) as { error: string; message: string } | ComplianceDraft;
      if (response.ok) return answer;
      const { error, message } = answer as { error: string; message: string };
      throw new JobRefused(error, message);
    },
  });
  /** `repo` is a name: the route gets the checkout it stands for. A path is not a name. */
  const checkout = async (input: Input): Promise<Input> => {
    if (typeof input.repo !== "string") return input;
    const repo = await refs.pathOf(input.repo);
    if (repo === null) throw new JobRefused("unknown_repo", "the machine does not know that repository");
    return { ...input, repo };
  };
  /** The route takes `owner/name` itself. */
  const slug = async (input: Input): Promise<Input> => (typeof input.repo === "string" ? { ...input, repo: parseSlug(input.repo) ?? input.repo } : input);

  return {
    design_spec: runner("/design/spec", DesignSpecRunInput, checkout),
    design_audit: runner("/design/audit", A11yRunInput, checkout),
    release_notes: runner("/compliance/release-notes", ReleaseNotesRunInput, slug),
    change_evidence: runner("/compliance/evidence/run", EvidenceRunInput, slug),
    status_report: runner("/compliance/status/run", StatusRunInput, slug),
    access_review: runner("/compliance/access/run", AccessRunInput, slug),
    ...(economy ? { economy_import: runner("/economy/import", EconomyRepoInput, checkout) } : {}),
  };
}
