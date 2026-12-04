import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

/** The folder the static files are served from. */
export const PUBLIC = join(dirname(fileURLToPath(import.meta.url)), '..', 'public');

/** The names of the files that can be served. */
export function listPublic() {
  return readdirSync(PUBLIC).sort();
}

/** The text of the static file with this name, for GET /static/:name. */
export function readPublic(name) {
  return readFileSync(join(PUBLIC, name), 'utf8');
}
