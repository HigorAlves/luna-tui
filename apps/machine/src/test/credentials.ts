// Credentials for tests: a store in memory, and the fixed ones the environment gives.
import type { CredentialKind } from "@hardness/contracts";

import type { CredentialStore, Secrets, ServiceCredential } from "../application/service-credentials.ts";

export function memoryCredentials(): CredentialStore & { saved: Map<string, ServiceCredential>; buried: Set<string> } {
  const saved = new Map<string, ServiceCredential>();
  const buried = new Set<string>();
  return {
    saved,
    buried,
    load: () => ({ credentials: [...saved.values()], tombstones: [...buried] }),
    save: (credential) => void saved.set(credential.id, credential),
    remove: (id) => void saved.delete(id),
    bury: (id) => void buried.add(id),
    unbury: (id) => void buried.delete(id),
  };
}

export function givenCredential(kind: CredentialKind, secrets: Secrets, over: Partial<ServiceCredential> = {}): ServiceCredential {
  const source = over.source ?? "env";
  return {
    id: `${source}-${kind}`, kind, source, host: kind === "github" ? "github.com" : kind === "slack" ? "slack.com" : "acme.atlassian.net", secrets,
    site: kind === "jira" ? "https://acme.atlassian.net" : null, email: kind === "jira" ? "me@acme.com" : null, cloudId: null, expiresAt: null, identity: null, scopes: null, problem: null, createdAt: null, updatedAt: null, ...over,
  };
}
