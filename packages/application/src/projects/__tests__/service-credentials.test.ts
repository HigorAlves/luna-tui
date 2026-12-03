import { describe, expect, it } from "vitest";

import type { CredentialIdentity } from "@hardness/contracts";
import { givenCredential, memoryCredentials } from "@hardness/testing/credentials";
import { UnsupportedHostError } from "@hardness/domain/projects";
import { CredentialKindError, CredentialRefused, type Identify, IdentityTakenError, NoCredential, NoSecretError, type ServiceCredential, ServiceCredentials } from "../service-credentials.ts";

const A = "ghp_aaaaaaaaaaaaaaaaAAAA";
const B = "ghp_bbbbbbbbbbbbbbbbBBBB";

function setup(options: { given?: ServiceCredential[]; identify?: Identify; store?: ReturnType<typeof memoryCredentials> } = {}) {
  const store = options.store ?? memoryCredentials();
  let n = 0;
  let clock = 0;
  const credentials = new ServiceCredentials({
    store,
    given: options.given ?? [],
    identify: options.identify ?? (async () => ({ identity: { id: 1, login: "ada" }, scopes: ["repo"], expiresAt: null })),
    mint: () => `c${++n}`,
    now: () => new Date(Date.UTC(2026, 0, 1, 0, 0, clock++)),
  });
  return { store, credentials };
}
const jira = (site: string, token?: string) => ({ kind: "jira" as const, site, email: "me@acme.com", ...(token ? { token } : {}) }) as { kind: "jira"; site: string; email: string; token: string };

describe("precedence and tombstones", () => {
  it("uses the store, then the environment, then a legacy file", async () => {
    const { credentials } = setup({ given: [givenCredential("github", { token: B }, { source: "file" }), givenCredential("github", { token: A })] });
    expect(credentials.list().map((c) => [c.id, c.source])).toEqual([["env-github", "env"], ["file-github", "file"]]);
    expect(credentials.primary("github")?.secrets.token).toBe(A);
    const stored = await credentials.create({ kind: "github", host: "github.com", token: B });
    expect(credentials.primary("github")?.id).toBe(stored.id);
    // A GitHub account of the environment is one more account, beside the stored ones; it is not put away by another.
    expect(credentials.active("github").map((c) => c.id)).toEqual([stored.id, "env-github"]);
  });

  it("the environment's GitHub account stays beside the stored ones, after a restart too; its own PUT and its own delete are what end it", async () => {
    const given = [givenCredential("github", { token: A })];
    const { credentials, store } = setup({ given });
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: B });
    expect(credentials.list().map((c) => [c.id, c.source])).toEqual([[id, "store"], ["env-github", "env"]]);
    expect(setup({ given, store }).credentials.list()).toHaveLength(2);
    await credentials.replace("env-github", { kind: "github", host: "github.com", token: `${A}2` });
    expect(credentials.list().map((c) => [c.id, c.source])).toEqual([[id, "store"], ["env-github", "store"]]);
    await credentials.remove("env-github");
    expect(setup({ given, store }).credentials.list().map((c) => c.id)).toEqual([id]);
  });

  it("the delete of another account leaves the environment's as it was: it was in use beside it, and takes nobody's place", async () => {
    const given = [givenCredential("github", { token: A })];
    const { credentials, store } = setup({ given });
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: B });
    await credentials.remove(id);
    expect(setup({ given, store }).credentials.list().map((c) => c.id)).toEqual(["env-github"]);
  });

  it("an environment that gave none does not come back in a deleted account's place", async () => {
    const { credentials, store } = setup();
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: B });
    await credentials.remove(id);
    expect(setup({ given: [givenCredential("github", { token: A })], store }).credentials.list()).toEqual([]);
  });

  it("a stored account that is the environment's own user takes its identity: the two are one account, not two to choose from", async () => {
    const { credentials } = setup({ given: [givenCredential("github", { token: A })] });
    await credentials.fill("github");
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: B });
    expect(await credentials.test(id)).toMatchObject({ ok: true });
    expect(credentials.list().map((c) => [c.id, c.identity !== null, c.problem?.code ?? null])).toEqual([[id, true, null], ["env-github", false, "identity_taken"]]);
  });

  it("stores a PUT on a fixed id under that id, and a restart keeps it over the environment", async () => {
    const given = [givenCredential("github", { token: A })];
    const { credentials, store } = setup({ given });
    expect(await credentials.replace("env-github", { kind: "github", host: "github.com", token: B })).toMatchObject({ id: "env-github", source: "store" });
    const again = setup({ given, store }).credentials;
    expect(again.list()).toHaveLength(1);
    expect(again.primary("github")?.secrets.token).toBe(B);
  });

  it("never lets the environment or a file take the place of a deleted one, after a restart too", async () => {
    const given = [givenCredential("github", { token: A }), givenCredential("github", { token: B }, { source: "file" })];
    const { credentials, store } = setup({ given });
    await credentials.remove("env-github");
    expect(credentials.primary("github")).toBeNull();
    expect(setup({ given, store }).credentials.list()).toEqual([]);
  });

  it("a stored credential of a kind blocks the environment's, with a secret or without one, and after a restart", async () => {
    const given = [givenCredential("jira", { token: "env-token-0123456789" })];
    const { credentials, store } = setup({ given });
    const { id } = await credentials.create(jira("other.atlassian.net", "stored-0123456789"));
    await credentials.replace(id, jira("third.atlassian.net"));
    expect(credentials.list().map((c) => [c.id, c.set])).toEqual([[id, false]]);
    expect(credentials.primary("jira")).toBeNull();
    expect(setup({ given, store }).credentials.primary("jira")).toBeNull();
    expect(setup({ given: [givenCredential("github", { token: A })], store }).credentials.primary("github")?.id).toBe("env-github");
  });

  it("deleting one of two stored ones leaves the other, and the environment stays away after the last one too", async () => {
    const given = [givenCredential("jira", { token: "env-token-0123456789" })];
    const { credentials, store } = setup({ given });
    const first = await credentials.create(jira("one.atlassian.net", "stored-0123456789"));
    const second = await credentials.create(jira("two.atlassian.net", "stored-0123456780"));
    await credentials.remove(first.id);
    expect(credentials.list().map((c) => c.id)).toEqual([second.id]);
    await credentials.remove(second.id);
    expect(setup({ given, store }).credentials.list()).toEqual([]);
  });

  it("a delete that stops half-way leaves the credential stored and in use, never one the environment replaced", async () => {
    const given = [givenCredential("github", { token: A })];
    const { credentials, store } = setup({ given });
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: B });
    store.remove = () => {
      throw new Error("EIO");
    };
    await expect(credentials.remove(id)).rejects.toThrow("EIO");
    const again = setup({ given, store }).credentials;
    expect(again.primary("github")?.id).toBe(id);
  });

  it("takes a deleted fixed id back on a PUT, and knows no other id", async () => {
    const { credentials } = setup({ given: [givenCredential("github", { token: A })] });
    await credentials.remove("env-github");
    expect(await credentials.replace("env-github", { kind: "github", host: "github.com", token: B })).toMatchObject({ set: true, source: "store" });
    await expect(credentials.replace("nope", { kind: "github", host: "github.com", token: B })).rejects.toBeInstanceOf(NoCredential);
    await expect(credentials.remove("nope")).rejects.toBeInstanceOf(NoCredential);
    await expect(credentials.remove("../x")).rejects.toBeInstanceOf(NoCredential);
  });
});

describe("what a view shows", () => {
  it("is never the secret: last4 only from 16 characters on", async () => {
    const { credentials } = setup();
    expect((await credentials.create({ kind: "github", host: "github.com", token: "a".repeat(11) + "LAST" })).last4).toBeNull();
    expect((await credentials.create({ kind: "github", host: "github.com", token: "a".repeat(12) + "LAST" })).last4).toBe("LAST");
    expect(JSON.stringify(credentials.list())).not.toContain("aaaa");
  });
});

describe("a host change", () => {
  it("clears the secret and what was known, unless a new secret comes with it", async () => {
    const { credentials } = setup({ identify: async (c) => ({ identity: { site: c.site!, accountId: "x", displayName: "Ada", timeZone: null } as CredentialIdentity, scopes: null, expiresAt: null }) });
    const { id } = await credentials.create(jira("acme.atlassian.net", "tok-acme-0123456789"));
    await credentials.test(id);
    const kept = await credentials.replace(id, jira("https://acme.atlassian.net/"));
    expect(kept).toMatchObject({ set: true, host: "acme.atlassian.net" });
    expect(kept.identity).not.toBeNull();
    expect(await credentials.replace(id, jira("evil.example.com"))).toMatchObject({ set: false, last4: null, identity: null, host: "evil.example.com" });
    expect(credentials.primary("jira")).toBeNull();
    await expect(credentials.test(id)).rejects.toBeInstanceOf(NoSecretError);
    expect(await credentials.replace(id, jira("other.atlassian.net", "tok-other-0123456789"))).toMatchObject({ set: true });
  });

  it("is refused for GitHub and for a Jira site that is not one, with nothing changed", async () => {
    const { credentials } = setup();
    await expect(credentials.create({ kind: "github", host: "github.evil.com", token: A })).rejects.toBeInstanceOf(UnsupportedHostError);
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: A });
    await expect(credentials.replace(id, { kind: "github", host: "ghe.acme.com", token: B })).rejects.toBeInstanceOf(UnsupportedHostError);
    await expect(credentials.replace(id, jira("acme.atlassian.net", B))).rejects.toBeInstanceOf(CredentialKindError);
    expect(credentials.primary("github")?.secrets.token).toBe(A);
  });

  it("another Slack user token drops the two other tokens unless they come with it: they were of the workspace before", async () => {
    const { credentials } = setup();
    const { id } = await credentials.create({ kind: "slack", userToken: "xoxp-0123456789", appToken: "xapp-0123456789", botToken: "xoxb-0123456789" });
    await credentials.replace(id, { kind: "slack", userToken: "xoxp-another-0123" });
    expect(credentials.primary("slack")?.secrets).toEqual({ userToken: "xoxp-another-0123" });
    await credentials.replace(id, { kind: "slack", userToken: "xoxp-third-01234", appToken: "xapp-third-01234", botToken: null });
    expect(credentials.primary("slack")?.secrets).toEqual({ userToken: "xoxp-third-01234", appToken: "xapp-third-01234" });
  });

  it("another Jira token does not keep the expiry of the one before", async () => {
    const { credentials } = setup();
    const { id } = await credentials.create({ ...jira("acme.atlassian.net", "tok-acme-0123456789"), expiresAt: "2026-02-01" });
    await credentials.replace(id, jira("acme.atlassian.net"));
    expect(credentials.primary("jira")?.expiresAt).toBe("2026-02-01");
    await credentials.replace(id, jira("acme.atlassian.net", "tok-next-0123456789"));
    expect(credentials.primary("jira")?.expiresAt).toBeNull();
  });

  it("keeps, replaces or drops Slack's two other tokens by themselves", async () => {
    const { credentials } = setup();
    const { id } = await credentials.create({ kind: "slack", userToken: "xoxp-0123456789", appToken: "xapp-0123456789", botToken: "xoxb-0123456789" });
    await credentials.replace(id, { kind: "slack", botToken: null });
    expect(credentials.primary("slack")?.secrets).toEqual({ userToken: "xoxp-0123456789", appToken: "xapp-0123456789" });
  });
});

describe("a test", () => {
  it("fills the identity and the scopes", async () => {
    const { credentials } = setup();
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: A });
    expect(await credentials.test(id)).toEqual({ ok: true, identity: { id: 1, login: "ada" }, scopes: ["repo"], expiresAt: null });
    expect(credentials.list()[0]).toMatchObject({ identity: { id: 1, login: "ada" }, scopes: ["repo"], problem: null });
  });

  it("says why the service refused it, with the secret taken out of the words", async () => {
    const { credentials } = setup({ identify: async () => Promise.reject(new CredentialRefused("unauthorized", `bad token ${A}`)) });
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: A });
    expect(await credentials.test(id)).toEqual({ ok: false, error: "unauthorized", message: "bad token [redacted]" });
    expect(credentials.list()[0]?.problem).toEqual({ code: "unauthorized", message: "bad token [redacted]" });
  });

  it("refuses a second credential of one identity, names the other and leaves its own null", async () => {
    const { credentials } = setup();
    const first = await credentials.create({ kind: "github", host: "github.com", token: A });
    const second = await credentials.create({ kind: "github", host: "github.com", token: B });
    await credentials.test(first.id);
    await expect(credentials.test(second.id)).rejects.toThrow(first.id);
    await expect(credentials.test(second.id)).rejects.toBeInstanceOf(IdentityTakenError);
    expect(credentials.list().find((c) => c.id === second.id)).toMatchObject({ identity: null, problem: { code: "identity_taken" } });
  });

  it("writes nothing over a secret that was replaced while it ran", async () => {
    let answer!: () => void;
    const waiting = new Promise<void>((resolve) => (answer = resolve));
    const { credentials } = setup({ identify: async () => (await waiting, { identity: { id: 1, login: "old" }, scopes: [], expiresAt: null }) });
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: A });
    const running = credentials.test(id);
    await credentials.replace(id, { kind: "github", host: "github.com", token: B });
    answer();
    await running;
    expect(credentials.list()[0]?.identity).toBeNull();
  });
});

describe("the redactor's secrets", () => {
  it("holds every token at once, and still holds one that was replaced or deleted", async () => {
    const { credentials } = setup({ given: [givenCredential("slack", { userToken: "xoxp-env-0123456789", botToken: "xoxb-env-0123456789" })] });
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: A });
    await credentials.replace(id, { kind: "github", host: "github.com", token: B });
    await credentials.remove(id);
    expect(Object.values(credentials.secrets()).sort()).toEqual([A, B, "xoxb-env-0123456789", "xoxp-env-0123456789"].sort());
  });
});

describe("a change", () => {
  it("is told with the credential already in place, once for each, and a listener that fails stops nothing", async () => {
    const { credentials } = setup();
    const seen: unknown[] = [];
    credentials.onChange(() => Promise.reject(new Error("no")));
    credentials.onChange((change) => void seen.push({ ...change, token: credentials.primary("github")?.secrets.token }));
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: A });
    await credentials.replace(id, { kind: "github", host: "github.com", token: B });
    await credentials.remove(id);
    expect(seen).toEqual([{ id, kind: "github", token: A }, { id, kind: "github", token: B }, { id, kind: "github", token: undefined }]);
  });
});

describe("who a credential belongs to", () => {
  it("is filled by itself when nobody tested it, told once, and not asked again", async () => {
    let asked = 0;
    const { credentials } = setup({ identify: async () => (asked++, { identity: { id: 1, login: "ada" }, scopes: ["repo"], expiresAt: null }) });
    const told: unknown[] = [];
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: A });
    credentials.onChange((change) => void told.push(change));
    await credentials.fill("github");
    await credentials.fill("github");
    expect(asked).toBe(1);
    expect(credentials.list()[0]).toMatchObject({ identity: { login: "ada" }, scopes: ["repo"] });
    expect(told).toEqual([{ id, kind: "github" }]);
  });

  it.each(["unreachable", "rate_limited"] as const)("that cannot be asked now (%s) is no problem of the credential: it is asked again", async (code) => {
    let down = true;
    const { credentials } = setup({ identify: async () => (down ? Promise.reject(new CredentialRefused(code, "no")) : { identity: { id: 1, login: "ada" }, scopes: [], expiresAt: null }) });
    await credentials.create({ kind: "github", host: "github.com", token: A });
    expect(await credentials.fill("github")).toBe("again");
    expect(credentials.list()[0]).toMatchObject({ problem: null, identity: null });
    down = false;
    expect(await credentials.fill("github")).toBe("done");
    expect(credentials.list()[0]?.identity).toMatchObject({ login: "ada" });
  });

  it("that the service refused is a problem on it, and is not asked again by itself", async () => {
    let asked = 0;
    const { credentials } = setup({ identify: async () => (asked++, Promise.reject(new CredentialRefused("unauthorized", "no"))) });
    await credentials.create({ kind: "github", host: "github.com", token: A });
    expect(await credentials.fill("github")).toBe("done");
    await credentials.fill("github");
    expect([credentials.list()[0]?.problem?.code, asked]).toEqual(["unauthorized", 1]);
  });

  it("is asked of every GitHub account, not the first alone, and one that is refused keeps none of the others from it", async () => {
    const C = "ghp_ccccccccccccccccCCCC";
    const { credentials } = setup({ identify: async (c) => (c.secrets.token === B ? Promise.reject(new CredentialRefused("unauthorized", "no")) : { identity: { id: c.secrets.token === A ? 1 : 3, login: c.secrets.token === A ? "ada" : "cy" }, scopes: [], expiresAt: null }) });
    for (const token of [A, B, C]) await credentials.create({ kind: "github", host: "github.com", token });
    expect(await credentials.fill("github")).toBe("done");
    expect(credentials.list().map((c) => [(c.identity as { login: string } | null)?.login ?? null, c.problem?.code ?? null])).toEqual([["ada", null], [null, "unauthorized"], ["cy", null]]);
  });

  it("says again when one of them could not be reached, and has filled the others", async () => {
    const { credentials } = setup({ identify: async (c) => (c.secrets.token === A ? Promise.reject(new CredentialRefused("unreachable", "no")) : { identity: { id: 2, login: "bo" }, scopes: [], expiresAt: null }) });
    for (const token of [A, B]) await credentials.create({ kind: "github", host: "github.com", token });
    expect(await credentials.fill("github")).toBe("again");
    expect(credentials.list()[1]?.identity).toMatchObject({ login: "bo" });
  });

  it("says when a new secret under an id is another user's than the one before, after a restart too, and not when it is the same user's", async () => {
    let user = 1;
    const store = memoryCredentials();
    const make = () => setup({ store, identify: async () => ({ identity: { id: user, login: `u${user}` }, scopes: [], expiresAt: null }) }).credentials;
    const credentials = make();
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: A });
    await credentials.fill("github");
    await credentials.replace(id, { kind: "github", host: "github.com", token: B });
    const again = make();
    const told: unknown[] = [];
    again.onChange((change) => void told.push(change));
    user = 2;
    await again.fill("github");
    expect(told).toEqual([{ id, kind: "github", identityChanged: true }]);
    await again.replace(id, { kind: "github", host: "github.com", token: `${B}2` });
    told.length = 0;
    await again.fill("github");
    expect(told).toEqual([{ id, kind: "github" }]);
  });

  it("is told after a test as well", async () => {
    const { credentials } = setup();
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: A });
    const told: unknown[] = [];
    credentials.onChange((change) => void told.push(change));
    await credentials.test(id);
    expect(told).toEqual([{ id, kind: "github" }]);
  });

  it("a listener may ask the credentials again: the change it hears of is over", async () => {
    const { credentials } = setup();
    let heard = 0;
    credentials.onChange(async ({ kind }) => {
      if (heard++ === 0) await credentials.fill(kind);
    });
    await credentials.create({ kind: "github", host: "github.com", token: A });
    expect(credentials.list()[0]?.identity).not.toBeNull();
  });
});
