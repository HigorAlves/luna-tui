import { readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

/** The folder the static files are served from. */
export const PUBLIC = join(dirname(fileURLToPath(import.meta.url)), '..', 'public');

/** The names of the files that can be served, without the text files. */
export function listPublic() {
  return readdirSync(PUBLIC)
    .filter((name) => !name.endsWith('.txt'))
    .sort();
}
