// Opens a file to send its bytes: one the machine recorded, inside one of the folders it may be in once every
// link is resolved, and a regular file itself. Folders on the way may be ones a container writes while it
// runs, so what was opened is checked to still be what the resolved path names.
import { constants } from "node:fs";
import { type FileHandle, lstat, open, realpath } from "node:fs/promises";
import { isAbsolute, join, relative, sep } from "node:path";

export interface OpenedFile {
  handle: FileHandle;
  size: number;
}

const isInside = (root: string, path: string): boolean => {
  const inner = relative(root, path);
  return inner !== "" && inner !== ".." && !inner.startsWith(`..${sep}`) && !isAbsolute(inner);
};

/** The open file, or null when it is not there, is no regular file, or is outside every root. `roots` are relative to `base`, and one that
 *  a link makes another folder is no root. The caller closes the file. `opening` is a test's way between the check and the open. */
export async function openInside(path: string, base: string, roots: readonly string[], opening: () => Promise<void> = async () => {}): Promise<OpenedFile | null> {
  if (!isAbsolute(path) || path.includes("\0")) return null;
  // The path's own last part is never a link, even one that leads inside: the machine records files, not links.
  if (!(await lstat(path).catch(() => null))?.isFile()) return null;
  const realBase = await realpath(base).catch(() => null);
  if (realBase === null) return null;
  const resolved = await Promise.all(roots.map(async (root) => ((await realpath(join(realBase, root)).catch(() => null)) === join(realBase, root) ? join(realBase, root) : null)));
  const allowed = resolved.filter((root) => root !== null);
  const real = await realpath(path).catch(() => null);
  if (real === null || !allowed.some((root) => isInside(root, real))) return null;
  await opening();
  const handle = await open(real, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK).catch(() => null);
  if (!handle) return null;
  try {
    const opened = await handle.stat();
    // A folder swapped for a link between the check and the open: the name resolves elsewhere now, or is another file.
    const now = (await realpath(real).catch(() => null)) === real ? await lstat(real).catch(() => null) : null;
    if (opened.isFile() && now !== null && now.ino === opened.ino && now.dev === opened.dev) return { handle, size: opened.size };
  } catch {
    // Falls through: what cannot be checked is not sent.
  }
  await handle.close();
  return null;
}
