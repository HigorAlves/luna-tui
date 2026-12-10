// The names the machine and the stage container agree on inside a run's folders: `/in` and `/out` in the container, `runs/<id>/in` and `runs/<id>/out` on the host.
// Both sides read and write these, so each name lives here once.

/** The files of a run folder. */
export const STAGE_FILE = {
  /** `/in/stage.json`: the StageInput the machine writes. */
  input: "stage.json",
  /** `/out/result.json`: the StageOutput the factory writes. */
  result: "result.json",
  /** `/out/events.jsonl`: every event of the run, the stage's end last. */
  events: "events.jsonl",
  /** `/out/ledger.json`: the implementer's slice ledger. */
  ledger: "ledger.json",
  /** `/out/files/qa/qa-manifest.json`: what the QA run left. */
  qaManifest: "qa-manifest.json",
  /** `/out/checks/scenario-reds.json`: the red scenarios, in the checks mailbox. */
  scenarioReds: "scenario-reds.json",
} as const;

/** `/out/checks`: the mailbox the machine and the container pass requests and answers through (checks, run slots, the loop judge, the tool-call guard). The guard file names are `GUARD_MAILBOX` in `guard.ts`.. */
export const CHECKS_DIR = "checks";

/** `/out/bundles`: the git bundles a Build container hands the machine. */
export const BUNDLES_DIR = "bundles";
