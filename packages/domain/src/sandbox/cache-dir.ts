/** Where the repo's cache volume is mounted, and what each package manager is told to keep
 *  there: a retry, or the next task of the same repo, installs from a warm cache instead of
 *  the network. The worktree keeps its own node_modules; this is the store behind it. */
export const CACHE_DIR = "/cache";
