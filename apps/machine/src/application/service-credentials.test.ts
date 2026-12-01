import { describe, expect, it } from "vitest";

import type { CredentialIdentity } from "@hardness/contracts";
import { givenCredential, memoryCredentials } from "../test/credentials.ts";
import { UnsupportedHostError } from "../domain/credential-host.ts";
import { CredentialKindError, CredentialRefused, type Identify, IdentityTakenError, NoCredential, NoSecretError, type ServiceCredential, ServiceCredentials } from "./service-credentials.ts";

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
    expect(credentials.active("github").map((c) => c.id)).toEqual([stored.id, "env-github", "file-github"]);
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
    for (const which of ["env-github", "stored"]) {
      const { credentials, store } = setup({ given });
      const id = which === "stored" ? (await credentials.create({ kind: "github", host: "github.com", token: B })).id : which;
      await credentials.remove(id);
      expect(credentials.primary("github"), which).toBeNull();
      expect(setup({ given, store }).credentials.list(), which).toEqual([]);
    }
  });

  it("leaves the environment's own credential while another stored one is left", async () => {
    const { credentials } = setup({ given: [givenCredential("github", { token: A })] });
    const first = await credentials.create({ kind: "github", host: "github.com", token: B });
    await credentials.create({ kind: "github", host: "github.com", token: `${B}2` });
    await credentials.remove(first.id);
    expect(credentials.list().map((c) => c.id)).toEqual(["c2", "env-github"]);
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
