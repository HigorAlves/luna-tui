// Builds a repository's image with docker on the host. The Dockerfile is generated here from the base's reference (already
// validated by `imageSpecOf`) and the machine's own image; the build context is an empty folder, the network is off, and no
// build argument, secret or mount is ever passed: nothing but the base's name comes from the repository. Everything is argv.
import { mkdtemp, mkdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { HOST_GIT } from "@hardness/domain/shared";
import type { ImageDocker } from "@hardness/application/sandbox";
import { toolchainProbe, toolchainWarnings } from "@hardness/domain/sandbox";
import { exec as hostExec } from "@adapters/process/exec.ts";
import { hostUser } from "./docker.ts";
import { type ExecResult } from "@hardness/application/shared";

type Run = (command: string, args: string[], options?: { timeoutMs?: number; signal?: AbortSignal }) => Promise<ExecResult>;

export const BUILD_TIMEOUT_MS = 10 * 60_000;
const PULL_TIMEOUT_MS = 10 * 60_000;
const CHECK_TIMEOUT_MS = 60_000;
/** The flags of a probe container: no network, no capability, read-only, small. Pulls nothing. */
const PROBE_FLAGS = ["run", "--rm", "--network", "none", "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--pids-limit", "64", "--memory", "256m"];
export const LAYER_KEY_LABEL = "dev.hardness.build";

/** The host's architecture in docker's words. */
const hostArch = (): string => (process.arch === "arm64" ? "arm64" : process.arch === "x64" ? "amd64" : process.arch);

/** The `RUN` that gives the host user (`uid:gid`, as `hostUser()` has it) a passwd and group entry, and `/tmp` as its home (the containers' writable `HOME`).
 *  A container runs as that uid, and a tool that looks up the current user (`ssh-keygen`, `whoami`) fails with "No user exists for uid" when the image has none.
 *  It reads the image's own files and does nothing for a uid or gid the image already names, so it holds for any base with a shell. */
export function hostUserRun(user: string): string {
  const match = /^(\d+):(\d+)$/.exec(user);
  if (!match) throw new Error(`the host user must be uid:gid, got "${user}"`);
  const [, uid, gid] = match;
  return [
    `RUN if ! grep -q '^[^:]*:[^:]*:${uid}:' /etc/passwd; then \\`,
    `      grep -q '^[^:]*:[^:]*:${gid}:' /etc/group || echo 'luna-host:x:${gid}:' >> /etc/group; \\`,
    `      echo 'luna-host:x:${uid}:${gid}:luna-host:/tmp:/bin/sh' >> /etc/passwd; \\`,
    "    fi",
  ].join("\n");
}

export function dockerfileFor(base: string, machineImage: string, user?: string): string {
  return [
    `FROM ${base}`,
    `COPY --from=${machineImage} /opt/luna /opt/luna`,
    "ENV PATH=/opt/luna/bin:$PATH LUNA_FACTORY_ROOT=/opt/luna/factory-src/apps/factory CODEX_HOME=/tmp/.codex EVE_TELEMETRY_DISABLED=1 GOTOOLCHAIN=local",
    "RUN mkdir -p /cache /work && chmod 0777 /cache",
    ...(user ? [hostUserRun(user)] : []),
    "WORKDIR /work",
    'ENTRYPOINT ["/opt/luna/bin/luna-stage"]',
    "",
  ].join("\n");
}

export function dockerImages(deps: { exec?: Run } = {}): ImageDocker {
  const run: Run = deps.exec ?? ((c, a, o) => hostExec(c, a, o));
  return {
    async layerKey(machineImage) {
      const out = await run("docker", ["image", "inspect", "--format", `{{index .Config.Labels "${LAYER_KEY_LABEL}"}}`, machineImage]);
      const key = out.code === 0 ? out.stdout.trim() || machineImage : machineImage;
      // The host user is in the image, so it is in the tag's hash: an image built for another user is not reused.
      const user = hostUser();
      return user ? `${key}+${user}` : key;
    },
    async imageId(image) {
      const out = await run("docker", ["image", "inspect", "--format", "{{.Id}}", image]);
      return out.code === 0 && out.stdout.trim() ? out.stdout.trim() : null;
    },
    async probeToolchains(image, toolchains, signal) {
      try {
        const out = await run("docker", [...PROBE_FLAGS, "--entrypoint", "sh", image, "-c", toolchainProbe(toolchains)], { timeoutMs: CHECK_TIMEOUT_MS, ...(signal ? { signal } : {}) });
        return out.code === 0 ? { ok: true, output: out.stdout } : { ok: false, reason: out.stderr.trim() || out.stdout.trim() || `docker exited with ${out.code}` };
      } catch (error) {
        return { ok: false, reason: error instanceof Error ? error.message : String(error) };
      }
    },
    async exists(tag) {
      return (await run("docker", ["image", "inspect", tag])).code === 0;
    },
    async checkBase(base, signal, toolchains = {}, options = {}) {
      if (options.local) {
        // An image this machine just built: it is in no registry, so nothing is pulled.
        if ((await run("docker", ["image", "inspect", base])).code !== 0) return { ok: false, reason: "the built image could not be found" };
      } else {
        const pulled = await run("docker", ["pull", "--quiet", base], { timeoutMs: PULL_TIMEOUT_MS, ...(signal ? { signal } : {}) });
        // A base that is only local (not in any registry) is used as it is; one that is neither pullable nor local is refused.
        if (pulled.code !== 0 && (await run("docker", ["image", "inspect", base])).code !== 0) return { ok: false, reason: `the base image could not be pulled: ${pulled.stderr || pulled.stdout}` };
      }
      const info = await run("docker", ["image", "inspect", "--format", "{{.Id}}|{{.Os}}|{{.Architecture}}", base]);
      const [digest, os, arch] = info.stdout.trim().split("|");
      if (info.code !== 0 || !digest?.startsWith("sha256:")) return { ok: false, reason: "the base image could not be inspected" };
      if (os !== "linux") return { ok: false, reason: `the base image is ${os}, not Linux` };
      if (arch !== hostArch()) return { ok: false, reason: `the base image's architecture is ${arch}, the host's is ${hostArch()}` };
      // A glibc loader in the image (musl images, such as Alpine, have none); the probe runs with no network, no capability, read-only.
      // The declared toolchains' version commands ride in the same probe: fixed commands for known tools, nothing from the repository's text.
      const tools = toolchainProbe(toolchains);
      const probe = await run(
        "docker",
        [...PROBE_FLAGS, "--entrypoint", "sh", base, "-c", `ls /lib64/ld-linux-* /lib/ld-linux-* /lib/*-linux-gnu/ld-linux-* 2>/dev/null | head -1; command -v git${tools ? `; ${tools}` : ""}`],
        { timeoutMs: CHECK_TIMEOUT_MS, ...(signal ? { signal } : {}) },
      );
      const lines = probe.stdout.trim().split("\n").map((l) => l.trim());
      if (!lines.some((l) => /ld-linux/.test(l))) return { ok: false, reason: "the base image is not glibc Linux with a shell (the machine's layer needs both)" };
      if (!lines.some((l) => /\/git$/.test(l))) return { ok: false, reason: "the base image has no git: the machine's layer does not carry it, so the base must" };
      // A toolchain the image does not satisfy is a warning for repo health, never a refusal.
      return tools ? { ok: true, digest, toolchainWarnings: toolchainWarnings(toolchains, probe.stdout) } : { ok: true, digest };
    },
    // The one build that runs a repository's own instructions, so it is the one that is reviewed: a person approved these exact bytes.
    // BuildKit refuses the per-run proxy's network, so it runs on the default network, with no secret, credential, build secret or SSH.
    async buildDockerfile(spec) {
      const dir = await mkdtemp(join(tmpdir(), "luna-devcontainer-"));
      try {
        // The context comes out of the commit's objects, so a checkout of another branch cannot change what is built.
        const tar = join(dir, "ctx.tar");
        const context = join(dir, "context");
        await mkdir(context);
        const { repoPath } = spec;
        const archive = await run("git", [...HOST_GIT, "-C", repoPath, "archive", "--format=tar", "-o", tar, `${spec.commit}:${spec.contextRel === "." ? "" : spec.contextRel}`], { timeoutMs: BUILD_TIMEOUT_MS, ...(spec.signal ? { signal: spec.signal } : {}) });
        if (archive.code !== 0) return { ok: false, log: [archive.stdout, archive.stderr].filter(Boolean).join("\n") };
        const unpacked = await run("tar", ["-xf", tar, "-C", context], { timeoutMs: BUILD_TIMEOUT_MS, ...(spec.signal ? { signal: spec.signal } : {}) });
        if (unpacked.code !== 0) return { ok: false, log: [unpacked.stdout, unpacked.stderr].filter(Boolean).join("\n") };
        const file = join(dir, "Dockerfile");
        await writeFile(file, spec.text, "utf8");
        // BuildKit reads `<Dockerfile>.dockerignore` beside the -f file over the context's .dockerignore: the approved copy goes there too.
        if (spec.ignore !== undefined) await writeFile(`${file}.dockerignore`, spec.ignore, "utf8");
        const args = Object.entries(spec.args).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)).flatMap(([k, v]) => ["--build-arg", `${k}=${v}`]);
        const out = await run("docker", ["build", "--progress", "plain", "--label", `dev.hardness.dockerfile=${spec.key}`, ...args, "-t", spec.tag, "-f", file, context], { timeoutMs: BUILD_TIMEOUT_MS, ...(spec.signal ? { signal: spec.signal } : {}) });
        const log = [out.stdout, out.stderr].filter(Boolean).join("\n");
        return out.code === 0 ? { ok: true, log } : { ok: false, log };
      } finally {
        await rm(dir, { recursive: true, force: true });
      }
    },
    async build(spec) {
      const dir = await mkdtemp(join(tmpdir(), "luna-image-"));
      try {
        const context = join(dir, "context");
        await mkdir(context);
        const file = join(dir, "Dockerfile");
        await writeFile(file, dockerfileFor(spec.base, spec.machineImage, hostUser()), "utf8");
        const out = await run(
          "docker",
          ["build", "--network", "none", "--pull=false", "--progress", "plain", "--label", `${LAYER_KEY_LABEL}=${spec.layerKey}`, "--label", `dev.hardness.base=${spec.baseDigest}`, "-t", spec.tag, "-f", file, context],
          { timeoutMs: BUILD_TIMEOUT_MS, signal: spec.signal },
        );
        return out.code === 0 ? { ok: true } : { ok: false, log: [out.stdout, out.stderr].filter(Boolean).join("\n") };
      } finally {
        await rm(dir, { recursive: true, force: true });
      }
    },
  };
}
