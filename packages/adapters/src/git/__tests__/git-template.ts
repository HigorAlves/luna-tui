import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

/**
 * A folder of git setup that is built once and copied for each test.
 * Put only the user's side in it: `repo/` and, with `origin`, its bare `remote.git/`.
 * A card's machine repository holds absolute paths, so each test still makes its own.
 */
export function gitTemplate(build: (root: string) => void, options: { origin?: boolean } = {}) {
  let template: string | undefined;
  return {
    /** A new real path that holds a copy of the template. */
    copy(prefix: string): string {
      if (!template) {
        const made = realpathSync(mkdtempSync(join(tmpdir(), "git-template-")));
        build(made);
        template = made;
      }
      const root = realpathSync(mkdtempSync(join(tmpdir(), prefix)));
      cpSync(template, root, { recursive: true });
      // The copied repository still names the template's remote.
      if (options.origin) execFileSync("git", ["-C", join(root, "repo"), "remote", "set-url", "origin", join(root, "remote.git")]);
      return root;
    },
  };
}

const IDENTITY = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"];
const inRepo = (repo: string, ...args: string[]) => execFileSync("git", ["-C", repo, ...IDENTITY, ...args], { encoding: "utf8" }).trim();

/** The user's repository: `repo/` on `main`, one commit "init" with `a.txt` = "a\n". */
export function plainRepo(root: string): void {
  const repo = join(root, "repo");
  mkdirSync(repo);
  inRepo(repo, "init", "-q", "-b", "main");
  writeFileSync(join(repo, "a.txt"), "a\n");
  inRepo(repo, "add", "-A");
  inRepo(repo, "commit", "-q", "-m", "init");
}

/** `plainRepo`, and a bare `remote.git` as its `origin`, with `main` pushed. Use it with `{ origin: true }`. */
export function remotedRepo(root: string): void {
  plainRepo(root);
  const remote = join(root, "remote.git");
  execFileSync("git", ["init", "-q", "--bare", "-b", "main", remote]);
  inRepo(join(root, "repo"), "remote", "add", "origin", remote);
  inRepo(join(root, "repo"), "push", "-q", "origin", "main");
}
