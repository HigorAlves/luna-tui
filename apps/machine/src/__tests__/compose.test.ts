// compose.yaml against the code: every variable the config reads reaches the container, and the credentials stay in a volume only the machine mounts.
import { mkdtempSync, readFileSync, readdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { parse } from "yaml";

import { loadConfig } from "../config.ts";

const ROOT = fileURLToPath(new URL("../../../../", import.meta.url));
interface Service {
  environment?: Record<string, string>;
  volumes?: string[];
}
const compose = parse(readFileSync(join(ROOT, "compose.yaml"), "utf8")) as { services: Record<string, Service>; volumes: Record<string, unknown> };
const machine = compose.services.machine!;

/** Read by the config and left out of the container, each for its reason (compose.yaml says it too). */
const LEFT_OUT: Record<string, string> = {
  GITHUB_TOKEN: "GH_TOKEN carries it, and is the one git uses",
  HOME: "the container's own",
  MACHINE_SANDBOX_POLICY: "a host path; its default file is in the mounted ~/.config/hardness, and a path that is not there would be no policy at all",
  MACHINE_MCP_SERVERS: "a host path; its default file is in the mounted ~/.config/hardness",
};

describe("compose.yaml", () => {
  it("passes every variable config.ts reads", () => {
    const source = readFileSync(join(ROOT, "apps/machine/src/config.ts"), "utf8");
    const read = new Set([...source.matchAll(/\benv\.([A-Z][A-Z0-9_]+)/g), ...source.matchAll(/\((?:env), "([A-Z][A-Z0-9_]+)"/g)].map((match) => match[1]!));
    expect(read.size).toBeGreaterThan(60);
    expect([...read].filter((name) => !(name in machine.environment!) && !(name in LEFT_OUT)).sort()).toEqual([]);
  });

  it("gives an unset variable as an empty one, which the config reads as unset", () => {
    const home = mkdtempSync(join(tmpdir(), "compose-home-"));
    const empty = Object.fromEntries(Object.keys(machine.environment!).map((name) => [name, ""]));
    const { apiToken: _, ...fromEmpty } = loadConfig({ ...empty, HOME: home });
    const { apiToken: __, ...fromNothing } = loadConfig({ HOME: home });
    expect(fromEmpty).toEqual(fromNothing);
  });

  it("never hands an engine's key or a second GitHub token to the machine from your shell", () => {
    for (const name of ["ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN", "OPENAI_API_KEY", "AI_GATEWAY_API_KEY", "TYPESAFE_API_KEY", "GITHUB_TOKEN"]) expect(machine.environment).not.toHaveProperty(name);
  });

  it("keeps the credentials in a named volume that only the machine mounts", () => {
    expect(compose.volumes).toHaveProperty("credentials");
    const mounts = Object.entries(compose.services).flatMap(([name, service]) => (service.volumes ?? []).filter((volume) => volume.startsWith("credentials:")).map((volume) => [name, volume]));
    expect(mounts).toEqual([["machine", `credentials:${machine.environment!.MACHINE_CREDENTIALS_DIR}`]]);
  });

  it("publishes the port the machine builds its addresses with", () => {
    expect(machine.environment!.MACHINE_PUBLIC_PORT).toBe("${MACHINE_DOCKER_PORT:-4318}");
  });

  it("is never taken down with its volumes by anything in the repository", () => {
    const files = ["package.json", "Makefile", "scripts/start.sh", ...readdirSync(join(ROOT, "scripts"), { recursive: true, encoding: "utf8" }).filter((f) => /\.(sh|mjs|ts)$/.test(f)).map((f) => join("scripts", f))];
    const down = files.filter((file) => /\bdown\b[^\n"&|;]*\s(-v|--volumes)\b|docker volume (rm|prune)|system prune/.test(readFileSync(join(ROOT, file), "utf8")));
    expect(down).toEqual([]);
  });
});
