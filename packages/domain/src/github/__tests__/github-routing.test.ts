import { describe, expect, it } from "vitest";

import { type Picks, NO_PICKS, ownerKey, parseRepo, repoKey, routeOf, slugOfRemote } from "../github-routing.ts";

const picks = (over: Partial<Picks>): Picks => ({ ...NO_PICKS, ...over });
const A = "acc-a";
const B = "acc-b";

describe("routeOf: an account whose new token's user is not confirmed yet", () => {
  it("answers for no pick of it, the repository's or the owner's, and says why", () => {
    const suspended = new Set([B]);
    expect(routeOf("acme/web", [A, B], picks({ repos: { "github.com/acme/web": B } }), suspended)).toEqual({ ok: false, why: expect.stringMatching(/the account chosen for acme\/web has a new token whose GitHub user is not confirmed yet/) });
    expect(routeOf("acme/api", [A, B], picks({ owners: { "github.com/acme": B } }), suspended)).toEqual({ ok: false, why: expect.stringMatching(/the account chosen for acme has a new token/) });
    expect(routeOf("acme/web", [A, B], picks({ repos: { "github.com/acme/web": A } }), suspended)).toEqual({ ok: true, account: A });
  });
});

describe("routeOf: which account a call goes to", () => {
  it.each<[string, string, string[], Partial<Picks>, string | RegExp]>([
    ["the only account", "acme/web", [A], {}, A],
    ["the account picked for the repository", "acme/web", [A, B], { repos: { "github.com/acme/web": B } }, B],
    ["the repository's pick over its owner's default", "acme/web", [A, B], { repos: { "github.com/acme/web": B }, owners: { "github.com/acme": A } }, B],
    ["the owner's default", "acme/api", [A, B], { owners: { "github.com/acme": B } }, B],
    ["a pick over the only account, when they are the same", "acme/web", [A], { repos: { "github.com/acme/web": A } }, A],
    ["an owner alone (an organisation's own calls)", "acme", [A, B], { owners: { "github.com/acme": B } }, B],
    ["names without regard to case", "ACME/Web", [A, B], { repos: { "github.com/acme/web": B } }, B],
    ["nobody: several accounts and none chosen", "acme/web", [A, B], {}, /no GitHub account is chosen for acme\/web/],
    ["nobody: a pick for another repository is not this one's", "acme/api", [A, B], { repos: { "github.com/acme/web": B } }, /no GitHub account is chosen for acme\/api/],
    ["nobody: a pick on another host is not this one's", "acme/web", [A, B], { repos: { "ghe.acme.dev/acme/web": B } }, /no GitHub account is chosen/],
    ["nobody: the picked account is gone, and the owner's default does not stand in", "acme/web", [A, B], { repos: { "github.com/acme/web": "gone" }, owners: { "github.com/acme": A } }, /the account chosen for acme\/web is not connected/],
    ["nobody: the picked account is gone, and the only account does not stand in", "acme/web", [A], { repos: { "github.com/acme/web": "gone" } }, /the account chosen for acme\/web is not connected/],
    ["nobody: the owner's default is gone", "acme/web", [A], { owners: { "github.com/acme": "gone" } }, /the account chosen for acme is not connected/],
    ["nobody: no account at all", "acme/web", [], {}, /no GitHub account is connected/],
    ["nobody, for an owner's own call: says to choose the owner's default", "acme", [A, B], { repos: { "github.com/acme/web": A } }, /^no GitHub account is chosen for acme, whose own calls go as its default account: choose one for acme$/],
  ])("%s", (_name, target, accounts, over, expected) => {
    const route = routeOf(target, accounts, picks(over));
    if (typeof expected === "string") expect(route).toEqual({ ok: true, account: expected });
    else {
      expect(route.ok).toBe(false);
      expect(route).toMatchObject({ why: expect.stringMatching(expected) });
    }
  });

  it("never takes a name of an object's own for a pick", () => {
    expect(routeOf("constructor", [A, B], NO_PICKS).ok).toBe(false);
    expect(routeOf("__proto__/x", [A, B], NO_PICKS).ok).toBe(false);
  });
});

describe("names", () => {
  it("reads host/owner/name, and nothing that is not", () => {
    expect(parseRepo("github.com/acme/web")).toEqual({ host: "github.com", owner: "acme", name: "web", slug: "acme/web" });
    expect(parseRepo("GitHub.com/acme/web")?.host).toBe("github.com");
    for (const bad of ["acme/web", "github.com/acme", "github.com/acme/web/x", "github.com//web", "github.com/acme/..", "github.com/../web", "github.com/acme/.", "github.com/ac me/web", "https://github.com/acme/web", "", "github.com/acme/-x;rm"]) expect(parseRepo(bad), bad).toBeNull();
  });

  it("keys owners and repositories with their host, without regard to case", () => {
    expect(ownerKey("GitHub.com", "Acme")).toBe("github.com/acme");
    expect(repoKey("github.com", "Acme", "Web")).toBe("github.com/acme/web");
  });
});

describe("slugOfRemote", () => {
  it("reads owner/name from ssh and https GitHub remotes, with or without .git, and names none when the host is not github.com", () => {
    const rows: [string, string | null][] = [
      ["git@github.com:Owner/Name.git", "Owner/Name"],
      ["https://github.com/owner/name", "owner/name"],
      ["https://github.com/owner/name.git\n", "owner/name"],
      ["ssh://git@github.com/owner/name.git", "owner/name"],
      ["https://gitlab.com/owner/name.git", null],
      ["", null],
      ["https://evil.example/github.com/owner/name.git", null],
      ["https://notgithub.com/owner/name.git", null],
      ["https://github.com.evil.example/owner/name.git", null],
      ["git@evil.example:github.com/owner/name.git", null],
      ["https://github.com/owner/..", null],
    ];
    for (const [url, slug] of rows) expect(slugOfRemote(url), url).toBe(slug);
  });
});
