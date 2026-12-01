// The credential store as files: one `<id>.json` per credential and one `<id>.deleted` per tombstone, mode 0600 in a 0700 folder. Each write goes to a
// temporary file beside it and is renamed over, so a stop leaves the old file or the new one, whole. Under compose the folder is a named volume only the
// machine mounts; under `pnpm dev` it is `$MACHINE_STATE_DIR/credentials`. No value is logged, nor put in an error's message.
import { randomBytes } from "node:crypto";
import { chmodSync, closeSync, fsyncSync, lstatSync, mkdirSync, openSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { CredentialIdentity, CredentialKind, CredentialProblem } from "@hardness/contracts";
import { z } from "zod";

import type { CredentialStore, ServiceCredential } from "../../application/service-credentials.ts";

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
  scopes: z.array(z.string()).nullable(),
  problem: CredentialProblem.nullable().catch(null),
  createdAt: z.string().nullable(),
  updatedAt: z.string().nullable(),
});

export function credentialFiles(dir: string, warn: (line: string) => void = (line) => console.warn(line)): CredentialStore {
  const path = (id: string, ending: "json" | "deleted"): string => {
    if (!ID.test(id)) throw new Error("not a credential id");
    return join(dir, `${id}.${ending}`);
  };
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
        if ((error as NodeJS.ErrnoException).code !== "ENOENT") warn(`credentials: the store cannot be read (${(error as NodeJS.ErrnoException).code ?? "error"})`);
      }
      for (const name of names) {
        const file = join(dir, name);
        // A write that a stop cut short.
        if (name.endsWith(".tmp")) {
          rmSync(file, { force: true });
          continue;
        }
        const [, id, ending] = /^(.+)\.(json|deleted)$/.exec(name) ?? [];
        if (!id || !ID.test(id) || !lstatSync(file).isFile()) continue;
        if (ending === "deleted") {
          tombstones.push(id);
          continue;
        }
        try {
          if ((lstatSync(file).mode & 0o077) !== 0) chmodSync(file, 0o600);
          const parsed = File.parse(JSON.parse(readFileSync(file, "utf8")));
          if (parsed.id !== id) throw new Error("another id");
          credentials.push({ ...parsed, source: "store" });
        } catch {
          // The parse error could quote the file, so only its name is said.
          warn(`credentials: ${name} is not a credential and was skipped`);
        }
      }
      return { credentials, tombstones };
    },
    save: (credential) => write(path(credential.id, "json"), JSON.stringify(File.parse(credential))),
    remove: (id) => rmSync(path(id, "json"), { force: true }),
    bury: (id) => write(path(id, "deleted"), JSON.stringify({ deletedAt: new Date().toISOString() })),
    unbury: (id) => rmSync(path(id, "deleted"), { force: true }),
  };
}
