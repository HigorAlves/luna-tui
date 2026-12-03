import { describe, expect, it } from "vitest";

import { parseSlug, repoRefs } from "../repo-refs.ts";

describe("a repository in a request", () => {
  it("is owner/name, with github.com before it or not, and never a path", () => {
    for (const given of ["acme/app", "github.com/acme/app", "GitHub.com/acme/app", " acme/app "]) expect(parseSlug(given)?.toLowerCase(), given).toBe("acme/app");
    for (const given of ["/Users/me/app", "app", "a/b/c", "ghe.acme.com/acme/app", "../app", "acme/..", "./app", "acme/app/", "", "acme/a pp", "~/app"]) expect(parseSlug(given), given).toBeNull();
  });
});

describe("repoRefs", () => {
  const asked: string[] = [];
  const refs = repoRefs({ resolve: async (slug) => (asked.push(slug), slug.toLowerCase() === "acme/app" ? "/r/app" : null), originOf: async (path) => (path === "/r/app" ? "acme/app" : path === "/r/broken" ? Promise.reject(new Error("no git")) : null) });

  it("is the checkout of a slug the machine knows, and null for another", async () => {
    expect(await refs.pathOf("github.com/acme/app")).toBe("/r/app");
    expect(await refs.pathOf("acme/other")).toBeNull();
  });

  it("leaves a path to the route's own check: it resolves nothing", async () => {
    asked.length = 0;
    expect(await refs.pathOf("/etc")).toBeNull();
    expect(asked).toEqual([]);
  });

  it("names a checkout as the wire does, and one with no remote by nothing", async () => {
    expect(await refs.nameOf("/r/app")).toBe("github.com/acme/app");
    expect(await refs.nameOf("/r/else")).toBeNull();
    expect(await refs.nameOf("/r/broken")).toBeNull();
  });
});
