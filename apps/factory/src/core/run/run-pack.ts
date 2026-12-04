// The pack as this run gets it. One case narrows it: verifying in a fix round on a shipped pull request (`context.fixDelta`, ship-fixes.ts).
// That run checks one fix and must not commit: the ship watch compares the head with the fix commit after it, and stops the round
// ("the branch changed while the fix was being checked") when the head moved. So the run is read-only for /work, and `git add` and
// `git commit` leave its command list. The machine still mounts /work writable, so the tests can run.
import type { Pack, StageInput } from "@hardness/contracts";

const COMMIT_COMMANDS = new Set(["git add", "git commit"]);

/** `pack`, narrowed for a fix round's verifying run; the same pack in every other case. */
export function packForRun<P extends Pack>(pack: P, input: Pick<StageInput, "pack" | "context">): P {
  if (pack.kind !== "agent" || input.pack !== "verifying" || !input.context.fixDelta) return pack;
  return { ...pack, writable: false, access: { ...pack.access, commands: pack.access.commands.filter((command) => !COMMIT_COMMANDS.has(command)) } };
}
