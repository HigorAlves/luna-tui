// Names and fixed arguments of the machine's git, with no I/O: the adapters run git with them, the use cases name the refs.

/** Every git command the machine runs on the host carries this: a stage can write into a
 *  workspace's .git dir, so a hook, a file-system monitor, an external diff driver, a submodule
 *  or an `ext::` transport it left there must never execute as you. */
export const HOST_GIT = [
  "--no-optional-locks",
  "--no-replace-objects",
  "-c", "core.hooksPath=/dev/null",
  "-c", "core.fsmonitor=",
  "-c", "diff.external=",
  "-c", "submodule.recurse=false",
  "-c", "protocol.ext.allow=never",
  // A redirect is a repository that was renamed or transferred: git would go on there with this one's token, and push to a repository nobody named.
  "-c", "http.followRedirects=false",
  // A repository's own setting for github.com would win over the line above: git takes the most specific URL that matches.
  "-c", "http.https://github.com/.followRedirects=false",
] as const;

/** A branch name git would accept as a positional: the default branch is read from a ref in the common git
 *  dir, which a writable stage can rewrite, so a name shaped like an option is never passed to git. */
const BRANCH_NAME = /^[A-Za-z0-9][\w./-]*$/;
export const isBranchName = (name: string): boolean => BRANCH_NAME.test(name) && !name.includes("..") && !name.includes("//") && !name.endsWith("/") && !name.endsWith(".lock");

/** Where a stacked card's base commit is recorded in its own repository (the machine's `M`),. Only the host writes it. */
export const BASE_REF = "refs/luna/base";

/** The most commits the machine takes from one parallel writer (RFC 0014): a writer builds a group of a plan's steps, one commit each and their fixes. */
export const MAX_WRITER_COMMITS = 60;
