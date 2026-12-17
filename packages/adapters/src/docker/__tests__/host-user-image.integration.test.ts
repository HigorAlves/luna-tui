// The RUN step the machine adds to a repository's image, run for real on a small public glibc image: the host's uid has a user,
// a group and a home, with the hardening of a stage container. Skipped, with the reason, without docker or the base image.
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, describe, expect, it } from "vitest";

import { hostUserRun } from "../image-build.ts";

const BASE = "node:24-bookworm-slim";
const probe = (...a: string[]) => {
  try {
    execFileSync("docker", a, { stdio: "ignore", timeout: 20_000 });
    return true;
  } catch {
    return false;
  }
};
const ready = probe("image", "inspect", BASE);
if (!ready) console.warn(`skipped: the host user image test needs docker and the local image ${BASE}`);

describe.skipIf(!ready)("the host user in an image, built for real", () => {
  const built: string[] = [];
  afterAll(() => {
    for (const tag of built) probe("rmi", "-f", tag);
  });
  const build = (user: string): string => {
    const tag = `luna-test-host-user:${user.replace(":", "-")}`;
    const dir = mkdtempSync(join(tmpdir(), "host-user-image-"));
    try {
      writeFileSync(join(dir, "Dockerfile"), `FROM ${BASE}\nUSER root\n${hostUserRun(user)}\n`);
      execFileSync("docker", ["build", "-q", "--network", "none", "--pull=false", "-t", tag, dir], { stdio: "ignore", timeout: 300_000 });
      built.push(tag);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
    return tag;
  };
  const run = (image: string, user: string, script: string): string =>
    execFileSync("docker", ["run", "--rm", "--network", "none", "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--user", user, "--entrypoint", "sh", image, "-c", script], { encoding: "utf8", timeout: 60_000 }).trim();

  it("names the host uid and gid, so `id -un` and getent work under the stage's hardening", () => {
    const image = build("4711:4712");
    expect(run(image, "4711:4712", "id -un; getent passwd 4711; getent group 4712")).toMatch(/^luna-host\nluna-host:x:4711:4712:.*:\/tmp:.*\nluna-host:x:4712:/);
  }, 300_000);

  it("changes nothing for a uid the image already has", () => {
    const image = build("1000:1000");
    expect(run(image, "1000:1000", "id -un; grep -c ':1000:' /etc/passwd")).toBe("node\n1");
  }, 300_000);
});
