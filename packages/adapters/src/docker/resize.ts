// Changing the size of a running container (RFC 0014, run slots): `docker update`, only for a container this machine started, by the id
// `docker run -d` printed for it. A name is never enough: a container someone else made, or one started under a name this machine reuses
// later, is not touched. A resize changes cpus, memory and swap and nothing else: no mount, network, credential or capability.
import { type HostCapacity, fitToHost } from "@hardness/domain/shared";
import { exec } from "@adapters/process/exec.ts";
import { type ExecResult } from "@hardness/application/shared";

const started = new Map<string, string>();

/** A container this machine just started: its name and the id `docker run -d` printed. */
export function recordContainer(name: string, id: string): void {
  const clean = id.trim();
  if (/^[0-9a-f]{12,64}$/i.test(clean)) started.set(name, clean);
}

/** The container is gone: its record goes too. */
export function forgetContainer(name: string): void {
  started.delete(name);
}

/** Whether this machine started a container of that name and it has not ended. */
export const startedHere = (name: string): boolean => started.has(name);

export type ResizeResult = { ok: true; size: { cpu: number; memoryGb: number } } | { ok: false; reason: string };

/**
 * Sets a started container's CPUs and memory (swap equal to memory, so a lowered limit is not a way to swap). The size is held to the
 * host as a container's own start is. Docker may refuse to lower memory below what is in use: that is a reason in the result, never a
 * throw, and the caller tries again later; nothing about the run depends on it.
 */
export async function resizeContainer(
  name: string,
  asked: { cpu: number; memoryGb: number },
  deps: { exec?: (command: string, args: string[]) => Promise<ExecResult>; host?: HostCapacity | null } = {},
): Promise<ResizeResult> {
  const id = started.get(name);
  if (!id) return { ok: false, reason: "not a container this machine started" };
  const size = fitToHost({ cpu: asked.cpu, memoryGb: asked.memoryGb }, deps.host ?? null).size;
  try {
    const run = deps.exec ?? exec;
    const result = await run("docker", ["update", "--cpus", `${size.cpu}`, "--memory", `${size.memoryGb}g`, "--memory-swap", `${size.memoryGb}g`, id]);
    if (result.code !== 0) return { ok: false, reason: (result.stderr || result.stdout).trim().slice(0, 300) || `docker update exited ${result.code}` };
    return { ok: true, size };
  } catch (error) {
    return { ok: false, reason: error instanceof Error ? error.message : String(error) };
  }
}
