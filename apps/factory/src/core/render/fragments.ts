// Shared passages of the model-facing text. A prompt template, a role body or a role's eve.md
// includes one with `{{> name}}`; the text is apps/factory/prompts/fragments/<name>.md. The include
// is resolved when the file is read (main.ts, delegate.ts, roles.ts, eve's compile.ts) and again,
// as a no-op, by the renderer, so what a run fingerprints is the text with every include in it.
// A name with no file fails the read: a fragment never renders empty.
import { existsSync, readFileSync, readdirSync, statSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

/** `{{> name}}`: a name is lower-case words joined by hyphens. */
const INCLUDE = /\{\{>\s*([a-z0-9]+(?:-[a-z0-9]+)*)\s*\}\}/g;
/** Anything that starts like an include, well formed or not. */
const OPENER = /\{\{>/;

/** The folder of the fragments, under a factory root (the folder that holds prompts/ and roles/). */
export const fragmentsDir = (factoryRoot: string): string => join(factoryRoot, "prompts", "fragments");

/** The factory root this module runs from: the nearest folder above it with prompts/ and roles/
 *  (apps/factory from the source, and from the bundle in dist/). */
function ownFactoryRoot(): string | null {
  let dir = dirname(fileURLToPath(import.meta.url));
  for (;;) {
    if (existsSync(join(dir, "prompts")) && existsSync(join(dir, "roles"))) return dir;
    const up = dirname(dir);
    if (up === dir) return null;
    dir = up;
  }
}

let ownDir: string | null | undefined;
/** The fragments of the factory this module belongs to; what the renderer uses when it is given none. */
export function defaultFragmentsDir(): string | null {
  if (ownDir === undefined) {
    const root = ownFactoryRoot();
    ownDir = root ? fragmentsDir(root) : null;
  }
  return ownDir;
}

/** Every fragment in `dir`, by name. */
export function listFragments(dir: string): string[] {
  if (!existsSync(dir) || !statSync(dir).isDirectory()) return [];
  return readdirSync(dir)
    .filter((f) => f.endsWith(".md"))
    .map((f) => f.slice(0, -3))
    .sort();
}

/** The text of one fragment, without its last line break. Throws when there is no such fragment. */
export function readFragment(dir: string, name: string, source = "the text"): string {
  const file = resolve(dir, `${name}.md`);
  if (!existsSync(file)) throw new Error(`${source} includes {{> ${name}}}, but there is no fragment ${name} (${join(dir, `${name}.md`)})`);
  const text = readFileSync(file, "utf8").replace(/\n+$/, "");
  if (OPENER.test(text)) throw new Error(`fragment ${name} includes another fragment; a fragment holds text only`);
  return text;
}

/** `text` with each `{{> name}}` replaced by that fragment. Text with no include comes back as it
 *  is, so this is safe to run twice. An unknown name, or a `{{>` that is not a well-formed
 *  include, throws: `source` names the file in the message. */
export function includeFragments(text: string, dir: string | null = defaultFragmentsDir(), source = "the text"): string {
  if (!OPENER.test(text)) return text;
  if (!dir) throw new Error(`${source} includes a fragment, but no fragments folder was found`);
  const out = text.replace(INCLUDE, (_m, name: string) => readFragment(dir, name, source));
  const bad = /\{\{>[^\n]*/.exec(out);
  if (bad) throw new Error(`${source} has a malformed include: ${bad[0].slice(0, 60)} (write {{> name}}, a name in lower-case words joined by hyphens)`);
  return out;
}

/** A prompt template as a run gets it: the file under prompts/, with its includes resolved. */
export function readTemplate(factoryRoot: string, file: string): string {
  return includeFragments(readFileSync(join(factoryRoot, "prompts", file), "utf8"), fragmentsDir(factoryRoot), `prompts/${file}`);
}
