// A role is a folder: apps/factory/roles/<role>/role.md holds a frontmatter with the role's one-line
// description and, after it, the body the model gets as the role's prompt. The frontmatter is
// for the harness. The description reaches a model when the role is a helper: as the subagent's
// description or in the delegate tool's list. The body may include shared fragments with
// `{{> name}}` (apps/factory/prompts/fragments/); they are resolved here, so every runtime and the
// fingerprint get the text with the fragments in it.
import type { AgentRole } from "@hardness/contracts";
import { readFileSync } from "node:fs";
import { join } from "node:path";

import { fragmentsDir, includeFragments } from "../render/fragments.ts";

export interface Role {
  description: string;
  body: string;
}

const FRONTMATTER = /^---\n([\s\S]*?)\n---\n/;

/** A frontmatter value: a double-quoted string is read as JSON, anything else as written. */
const scalar = (raw: string): string => (raw.startsWith('"') && raw.endsWith('"') ? (JSON.parse(raw) as string) : raw);

/** The fragments a roles folder's bodies include: the prompts/fragments folder beside it. */
const fragmentsOf = (rolesDir: string): string => fragmentsDir(join(rolesDir, ".."));

/** A file of a role (role.md, eve.md) with its includes resolved. */
export function readRoleFile(rolesDir: string, role: AgentRole, file: string): string {
  return includeFragments(readFileSync(join(rolesDir, role, file), "utf8"), fragmentsOf(rolesDir), `roles/${role}/${file}`);
}

/** The role's description and its body, the body byte for byte as it follows the frontmatter, with
 *  each `{{> name}}` replaced by its fragment. */
export function readRole(rolesDir: string, role: AgentRole): Role {
  const text = readRoleFile(rolesDir, role, "role.md");
  const head = FRONTMATTER.exec(text);
  if (!head) return { description: "", body: text };
  const fields = new Map(
    head[1]!
      .split("\n")
      .filter((line) => line.includes(":"))
      .map((line) => [line.slice(0, line.indexOf(":")).trim(), scalar(line.slice(line.indexOf(":") + 1).trim())]),
  );
  return { description: fields.get("description") ?? "", body: text.slice(head[0].length) };
}
