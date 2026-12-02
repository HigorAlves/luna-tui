// The one rule Build's regression sweep and Verify share for a red test check: its failing test files run again on their own before the change is
// blamed. A file the change does not reach (nor anything that depends on it) runs up to twice, since the change cannot have caused a load-dependent
// failure there; one it reaches, or one that cannot be placed, runs once. A file that passes on a rerun is a flake, noted and never sent back.
import { failingTestFiles, narrowedArgv, touchesChange } from "../../domain/base-rerun.ts";

/** Reruns of failing files the change does not reach. */
export const UNTOUCHED_RERUNS = 2;

export interface Rerun {
  files: string[];
  /** The rerun that passed (1-based), or 0 when none did. */
  passedOn: number;
  ran: number;
  most: number;
  outsideChange: boolean;
}

/** Reruns a red check's failing files alone; null when they cannot be named or the check cannot be narrowed to them (then nothing ran). `run` gives the exit
 *  code, or null when the rerun could not run at all (which ends the reruns). */
export async function rerunFailingFiles(o: { text: string; argv: string[]; reach: readonly string[] | null; folder?: string | undefined; run: (argv: string[]) => Promise<number | null> }): Promise<Rerun | null> {
  const files = failingTestFiles(o.text);
  const narrowed = narrowedArgv(o.argv, files);
  if (!narrowed) return null;
  const outsideChange = files.every((f) => !touchesChange(f, o.reach, o.folder));
  const most = outsideChange ? UNTOUCHED_RERUNS : 1;
  let passedOn = 0;
  let ran = 0;
  for (; ran < most && passedOn === 0; ran++) {
    const code = await o.run(narrowed);
    if (code === null) break;
    if (code === 0) passedOn = ran + 1;
  }
  return { files, passedOn, ran, most, outsideChange };
}
