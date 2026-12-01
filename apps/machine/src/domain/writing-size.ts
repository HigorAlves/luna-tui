// The size a container has while its agent only writes (RFC 0014): `sandbox.writing` of luna.yaml, held inside the sandbox's own size.
// Pure. The sandbox size it is given is already the one held to the owner's policy and the host, so the writing size never exceeds either.

/** Memory below which `sandbox.writing.memory_gb` is raised: the agent's own tools, its git and its reads need this much to run at all, and a container is never killed for being small. */
export const WRITING_MEMORY_FLOOR_GB = 2;

/** The size while writing, or null when it is the sandbox's size (nothing set, or no smaller): then nothing is ever resized. A field the repository leaves out is the sandbox's. */
export function writingSizeOf(full: { cpu: number; memoryGb: number }, writing: { cpu: number | null; memory_gb: number | null }): { cpu: number; memoryGb: number } | null {
  if (writing.cpu === null && writing.memory_gb === null) return null;
  const cpu = Math.min(full.cpu, writing.cpu ?? full.cpu);
  const memoryGb = Math.min(full.memoryGb, Math.max(WRITING_MEMORY_FLOOR_GB, writing.memory_gb ?? full.memoryGb));
  return cpu === full.cpu && memoryGb === full.memoryGb ? null : { cpu, memoryGb };
}
