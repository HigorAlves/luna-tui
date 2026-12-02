// The credential store as files: one `<id>.<kind>.json` per credential and one `<id>.deleted` per tombstone, mode 0600 in a 0700 folder. Each write goes to a
// temporary file beside it and is renamed over, so a stop leaves the old file or the new one, whole. Under compose the folder is a named volume only the
// machine mounts; under `pnpm dev` it is `$MACHINE_STATE_DIR/credentials`. No value is logged, nor put in an error's message. It fails closed: a folder that
// is there and cannot be read stops the machine from starting, and a file that cannot be read is that credential with no secret, so in neither case does
// the environment come back in place of what a person stored or deleted.
import { randomBytes } from "node:crypto";
import { chmodSync, closeSync, fsyncSync, lstatSync, mkdirSync, openSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { CredentialIdentity, CredentialKind, CredentialProblem } from "@hardness/contracts";
import { z } from "zod";

import type { CredentialStore, ServiceCredential } from "../../application/service-credentials.ts";
import { GITHUB_HOST, SLACK_HOST } from "../../domain/credential-host.ts";

const ID = /^[a-z0-9][a-z0-9-]{0,63}$/;
const File = z.object({
  id: z.string().regex(ID),
  kind: CredentialKind,
  host: z.string(),
  secrets: z.object({ token: z.string().optional(), userToken: z.string().optional(), appToken: z.string().optional(), botToken: z.string().optional() }),
  site: z.string().nullable(),
  email: z.string().nullable(),
  cloudId: z.string().nullable(),
  expiresAt: z.string().nullable(),
  identity: CredentialIdentity.nullable().catch(null),
  formerIdentity: CredentialIdentity.nullable().optional().catch(null),
  scopes: z.array(z.string()).nullable(),
  problem: CredentialProblem.nullable().catch(null),
  createdAt: z.string().nullable(),
  updatedAt: z.string().nullable(),
});

const NAME = /^([a-z0-9][a-z0-9-]{0,63})\.(github|jira|slack)\.json$/;
const TOMBSTONE = /^([a-z0-9][a-z0-9-]{0,63})\.deleted$/;
/** A write of this store that a stop cut short; nothing else that ends alike. */
const HALF_WRITTEN = /^[a-z0-9][a-z0-9-]{0,63}\.(?:(?:github|jira|slack)\.json|deleted)\.[0-9a-f]{12}\.tmp$/;

const codeOf = (error: unknown): string => (error as NodeJS.ErrnoException).code ?? "error";

/** What is left of a credential whose file cannot be read: that it is there. */
const unreadable = (id: string, kind: CredentialKind): ServiceCredential => ({ id, kind, source: "store", host: kind === "github" ? GITHUB_HOST : kind === "slack" ? SLACK_HOST : "", secrets: {}, site: null, email: null, cloudId: null, expiresAt: null, identity: null, scopes: null, problem: null, createdAt: null, updatedAt: null });

export function credentialFiles(dir: string, warn: (line: string) => void = (line) => console.warn(line)): CredentialStore {
  const checked = (id: string): string => {
    if (!ID.test(id)) throw new Error("not a credential id");
    return id;
  };
  const fileOf = (id: string, kind: CredentialKind) => join(dir, `${checked(id)}.${kind}.json`);
  const tombstoneOf = (id: string) => join(dir, `${checked(id)}.deleted`);
  const ready = (): void => {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    chmodSync(dir, 0o700);
  };
  const write = (target: string, text: string): void => {
    ready();
    const tmp = `${target}.${randomBytes(6).toString("hex")}.tmp`;
    try {
      const fd = openSync(tmp, "wx", 0o600);
      try {
        writeFileSync(fd, text);
        fsyncSync(fd);
      } finally {
        closeSync(fd);
      }
      chmodSync(tmp, 0o600);
      renameSync(tmp, target);
    } catch (error) {
      rmSync(tmp, { force: true });
      throw error;
    }
  };
  return {
    load() {
      const credentials: ServiceCredential[] = [];
      const tombstones: string[] = [];
      let names: string[] = [];
      try {
        names = readdirSync(dir).sort();
      } catch (error) {
        // Only a folder that is not there is an empty store.
        if (codeOf(error) === "ENOENT") return { credentials, tombstones };
        throw new Error(`the credential store ${dir} cannot be read (${codeOf(error)}): the machine does not start without it, as it would take the environment's credentials for the stored ones`);
      }
      for (const name of names) {
        const file = join(dir, name);
        const isFile = lstatSync(file).isFile();
        if (HALF_WRITTEN.test(name)) {
          if (isFile) rmSync(file, { force: true });
          continue;
        }
        if (!isFile) continue;
        const buried = TOMBSTONE.exec(name)?.[1];
        if (buried) tombstones.push(buried);
        const [, id, kind] = NAME.exec(name) ?? [];
        if (!id || !kind) continue;
        try {
          if ((lstatSync(file).mode & 0o077) !== 0) chmodSync(file, 0o600);
          const parsed = File.parse(JSON.parse(readFileSync(file, "utf8")));
          if (parsed.id !== id || parsed.kind !== kind) throw new Error("another credential");
          credentials.push({ ...parsed, source: "store" });
        } catch {
          // The parse error could quote the file, so only its name is said.
          warn(`credentials: ${name} cannot be read: it counts as stored with no secret until it is replaced or deleted`);
          credentials.push(unreadable(id, kind as CredentialKind));
        }
      }
      return { credentials, tombstones };
    },
    save: (credential) => write(fileOf(credential.id, credential.kind), JSON.stringify(File.parse(credential))),
    remove: (id) => {
      for (const kind of CredentialKind.options) rmSync(fileOf(id, kind), { force: true });
    },
    bury: (id) => write(tombstoneOf(id), JSON.stringify({ deletedAt: new Date().toISOString() })),
    unbury: (id) => rmSync(tombstoneOf(id), { force: true }),
  };
}
