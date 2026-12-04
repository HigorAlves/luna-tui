// The path-free forms of `POST /github/pr` and `POST /github/clone`, beside the forms with a path: the same routes, no database.
import type { OpenBranchInput, OpenPrInput } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { NoAccountError } from "@hardness/application/shared";
import { NoBranchError, type PrDeskPort, UnsupportedHostError } from "@hardness/application/github";
import { CloneError } from "@hardness/application/github";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";
import { githubErrors } from "../github-area.routes.ts";

function setup() {
  const did: string[] = [];
  const prDesk = {
    openPr: async (input: OpenPrInput) => (did.push(`push ${input.path} ${input.branch}`), { url: "u1", number: 1, isDraft: input.draft }),
    openBranch: async (input: OpenBranchInput) => {
      if (input.branch === "missing") throw new NoBranchError("o/a", input.branch);
      if (input.branch === "nobody") throw new NoAccountError("no GitHub account is chosen for o/a");
      if (!input.repo.startsWith("github.com/")) throw new UnsupportedHostError("ghe.acme.dev");
      did.push(`open ${input.repo} ${input.branch} ${input.body}|${input.draft}`);
      return { url: "u2", number: 2, isDraft: input.draft };
    },
    cloneByName: async (repo: string) => {
      if (repo.endsWith("/taken")) throw new CloneError('a folder named "taken" is there already');
      return { slug: "o/web", dest: "/repos/web" };
    },
    cloneDest: async (dest: string) => dest,
  } as unknown as PrDeskPort;
  const pulls = { clone: async (repo: string, dest: string) => void did.push(`clone ${repo} ${dest}`) } as never;
  const app = createApp({ db: {} as never, pipeline: {} as never, bus: new Bus(), engineBudgets: { standings: async () => [] } as never, prDesk, pulls, areas: [{ id: "github", onError: githubErrors }] });
  const post = async (path: string, body: unknown) => {
    const res = await app.request(path, { method: "POST", body: JSON.stringify(body), headers: { "content-type": "application/json" } });
    return { status: res.status, body: (await res.json()) as Record<string, unknown> };
  };
  return { did, post };
}

describe("POST /github/pr", () => {
  it("with a repository opens the PR of a branch already on the host, and pushes nothing", async () => {
    const { post, did } = setup();
    expect(await post("/github/pr", { repo: "github.com/o/a", branch: "feat/x", title: "Feat" })).toEqual({ status: 201, body: { url: "u2", number: 2, isDraft: false } });
    expect(did).toEqual(["open github.com/o/a feat/x |false"]);
  });

  it("with a path pushes, as it always did, and answers the same", async () => {
    const { post, did } = setup();
    expect(await post("/github/pr", { path: "/repos/a", branch: "feat/x", title: "Feat", draft: true })).toEqual({ status: 201, body: { url: "u1", number: 1, isDraft: true } });
    expect(did).toEqual(["push /repos/a feat/x"]);
  });

  it("refuses a branch that is not on the host (409 no_branch), an unchosen account and another host", async () => {
    const { post } = setup();
    const of = (over: object) => post("/github/pr", { repo: "github.com/o/a", branch: "b", title: "T", ...over });
    expect(await of({ branch: "missing" })).toMatchObject({ status: 409, body: { error: "no_branch" } });
    expect(await of({ branch: "nobody" })).toMatchObject({ status: 409, body: { error: "no_account" } });
    expect(await of({ repo: "ghe.acme.dev/o/a" })).toMatchObject({ status: 400, body: { error: "unsupported_host" } });
  });

  it("refuses a body that is neither form, a repository that is no host/owner/name and a branch git would read as an option, and says why", async () => {
    const { post, did } = setup();
    for (const body of [{ branch: "b", title: "T" }, { repo: "o/a", branch: "b", title: "T" }, { repo: "github.com/o/a", branch: "--mirror", title: "T" }]) expect(await post("/github/pr", body), JSON.stringify(body)).toMatchObject({ status: 400, body: { error: "invalid_request" } });
    expect((await post("/github/pr", { path: "/repos/a", branch: "has space", title: "T" })).body.message).toMatch(/not a name git takes/);
    expect(did).toEqual([]);
  });
});

describe("POST /github/clone", () => {
  it("with a repository alone clones under the folder the machine sees, and answers no path", async () => {
    const { post, did } = setup();
    expect(await post("/github/clone", { repo: "github.com/o/web" })).toEqual({ status: 202, body: { repo: "github.com/o/web", cloning: true } });
    expect(did).toEqual(["clone o/web /repos/web"]);
  });

  it("with a folder clones there, as it always did", async () => {
    const { post, did } = setup();
    expect(await post("/github/clone", { repo: "o/web", dest: "/repos/x" })).toEqual({ status: 202, body: { repo: "o/web", dest: "/repos/x", cloning: true } });
    expect(did).toEqual(["clone o/web /repos/x"]);
  });

  it("refuses a folder another repository holds, and a body that is neither form", async () => {
    const { post, did } = setup();
    expect(await post("/github/clone", { repo: "github.com/o/taken" })).toMatchObject({ status: 400, body: { error: "invalid_request" } });
    expect((await post("/github/clone", { repo: "o/web" })).status).toBe(400);
    expect((await post("/github/clone", { repo: "github.com/o/web", dest: 3 })).status).toBe(400);
    expect(did).toEqual([]);
  });
});

describe("?host= on a route that names a repository in its path", () => {
  it("is github.com, and any other is refused before anything is asked", async () => {
    const { post } = setup();
    expect(await post("/github/prs/o/a/3/ready?host=ghe.acme.dev", {})).toMatchObject({ status: 400, body: { error: "unsupported_host" } });
  });
});

it("leaves any other error to the app", () => {
  expect(githubErrors(new Error("boom"), {} as never)).toBeNull();
});
