// `pnpm eval` entry: the subcommands of the ground-truth loop and the scorecard, and the replay run by default.
//
//   pnpm eval --pack <p> --engine <e> ...                    replay a pack's cases (run.ts)
//   pnpm eval harvest --pack <decision> [--since <date>] [--with-truth] [--all] [--include-images]   (--include-images: design_parity only)
//   pnpm eval dataset push --pack <decision> [--queue <id or name>] [--records]
//   pnpm eval dataset pull --pack <decision> [--write-labels]
//   pnpm eval records [--task <id>] [--pack <p>] [--since <date>] [--sizes]   one line per decision record: what the machine did, its state, its truth
//   pnpm eval label --pack <p> --record <id> --set <question>=<value>... [--note <text>]   a person's label, written on this computer
//   pnpm eval label --pack <p> --next                         the oldest record with no person label, and the command to label it
//   pnpm eval label push --queue <queue id> [--pack <p>] [--since <date>]   the records still waiting for a label, to the local labelling queue
//   pnpm eval cases [--pack <p>]                              a table of the cases for a person to read: kind, label, the criterion, the twin, the second reading
//   pnpm eval preflight                                       what a baseline run needs, checked without a model call; exits 1 when a check fails
//   pnpm eval calibrate --pack <p> [--since <date>] [--target 0.9] [--with-outcome] [--out <file>]   proposes the confidence bars from ground truth, with the evidence; changes nothing
//   pnpm eval calibrate --weights [--machine triage|ticket|conversation] [--out <file>]   proposes the priority weights and bands from the priority files; changes nothing
//   pnpm eval baseline-plan [--engines a,b,c] [--efforts a,b] prints the baseline commands and runs none; --efforts adds the agent packs
//   pnpm eval prune-runs [--older-than 30]                    removes run folders under evals/.runs older than that many days
//   pnpm eval propose --repo <abs path> [--machine <url>] [--dry-run]   posts the scorecards to the machine, which drafts a luna.yaml proposal card for the repo
//   pnpm eval admit --pack <p> --engine <e> --against <claude:*> [--write]   whether the engine may join a pack that reads images: its saved baseline against Claude's; exits 0 on a pass, 1 on a fail, 2 on a missing baseline
//   pnpm eval build-helper --engine <e> [--case <id>]... [--no-baseline] [--dry] [--image <tag>]   `implementing` on 3 cards (a logic slice and a UI slice) with the ui-designer helper, and with delegation off; reports both slices committed, scope, picks, conflicts and wall clock. Local only
//   pnpm eval check-case [--pack <p>]... [--case <id>]... [--leg right|base|wrong|all] [--golden] [--no-docker] [--keep] [--image <tag>]   the golden self-test of the agent packs' cases: no model; exits 1 when a case misbehaves
//   pnpm eval scorecard                    evals/scorecard.md over every decision baseline
//   pnpm eval defaults [--write] [--except <pack>...]              the default per slot by the scorecard's rule; --write updates packages/contracts/src/decisions/decision-defaults.json
import { DECISION_DEFAULTS, EngineId, PACKS, PackId, decisionEngines } from "@hardness/contracts";
import { machineCredentials } from "@hardness/adapters/credentials";
import { imageExists } from "@hardness/adapters/docker";
import { DecisionLog, machineStateDir } from "@hardness/machine/decisions";
import { buildTelemetry, tracesFromEnv } from "@hardness/machine/telemetry";
import { collectorGate } from "./src/collector.ts";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

import { type DefaultsEntry, proposalCandidates } from "./src/candidates.ts";
import { admission, admissionPath } from "./src/admission.ts";
import { decisionPack } from "./src/labels.ts";
import { baselineHashes, changedLines, readLedger, writeLedger } from "./src/baseline-ledger.ts";
import { labelFor, nextToLabel, renderNext, setLabel } from "./src/label.ts";
import { harvestParity } from "./src/harvest-parity.ts";
import { runHarvest, runLabelPush, runPull, runPush } from "./src/loop.ts";
import { agentPacksWithCases, baselinePlan, parseEfforts } from "./src/baseline-plan.ts";
import { renderBars } from "./src/propose.ts";
import { pruneRuns } from "./src/prune-runs.ts";
import { writeReport } from "./src/report-out.ts";
import { proposeWeights, readPriorityFiles, renderWeights } from "./src/weights.ts";
import { casesTable, decisionPackIds, preflight } from "./src/preflight.ts";
import { folderMegabytes, priorityHints, printable, recordsReport, stripUnsafe } from "./src/records.ts";
import { type Proposal, PINNED, buildDefaultsFile, loadAgentBaselines, loadBaselines, proposeDefaults, renderScorecard } from "./src/scorecard.ts";

const EVALS = dirname(fileURLToPath(import.meta.url));
const DEFAULTS_FILE = resolve(EVALS, "..", "packages", "contracts", "src", "decisions", "decision-defaults.json");
const [command, sub] = process.argv.slice(2);

function fail(message: string): never {
  process.stderr.write(`eval: ${message}\n`);
  process.exit(2);
}

const decisionOf = (raw: string | undefined): PackId => {
  const pack = PackId.safeParse(raw).data;
  if (!pack || !decisionPack(pack)) fail("--pack must be a decision pack");
  return pack;
};

/** A pack whose cases `cases` lists: a decision pack, or an agent pack. */
const casePackOf = (raw: string | undefined): PackId => {
  const pack = PackId.safeParse(raw).data;
  if (!pack || PACKS[pack].kind === "script") fail("--pack must be a decision or an agent pack");
  return pack;
};

/** The state dir's log, read by the machine's own rule for where the state dir is. */
const log = () => new DecisionLog({ stateDir: machineStateDir() });

async function telemetry() {
  const gate = await collectorGate(tracesFromEnv());
  if (!gate.ok) fail(gate.line);
  const found = await buildTelemetry(tracesFromEnv());
  if (found.mode === "off") fail("no Laminar: set LMNR_PROJECT_API_KEY (or put the key in ~/.config/hardness/lmnr-project-api-key)");
  return found;
}

if (command === "harvest") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { pack: { type: "string" }, since: { type: "string" }, "with-truth": { type: "boolean", default: false }, all: { type: "boolean", default: false }, "include-images": { type: "boolean", default: false } } });
  const since = values.since ? new Date(values.since) : undefined;
  if (since && Number.isNaN(since.getTime())) fail("--since must be a date, like 2026-11-01");
  if (values.pack === "design_parity") {
    // Waivers are not decision records: they come from the machine's ground-truth folder, and make cases with their own frame and capture (RFC 0013).
    const parity = harvestParity({ stateDir: machineStateDir(), out: EVALS, ...(since ? { since } : {}), includeImages: values["include-images"] });
    console.log(`wrote ${parity.written.length}: ${parity.written.join(", ") || "-"}\nkept (already cases) ${parity.kept.length}`);
    for (const r of parity.refused) console.log(`refused ${printable(r.id)}: ${printable(r.reason)}`);
    for (const image of parity.images) console.log(`image written: ${printable(image)}`);
    if (parity.images.length > 0) console.log("each image above holds the user's app or design: look at every one before committing it");
    process.exit(0);
  }
  const pack = decisionOf(values.pack);
  const out = await runHarvest(EVALS, pack, log(), { ...(since ? { since } : {}), withTruth: values["with-truth"], all: values.all });
  console.log(`wrote ${out.written.length}: ${out.written.join(", ") || "-"}\nkept (already cases) ${out.kept.length}`);
  for (const r of out.refused) console.log(`refused ${r.id}: ${r.reason}`);
} else if (command === "dataset" && (sub === "push" || sub === "pull")) {
  const { values } = parseArgs({ args: process.argv.slice(4), options: { pack: { type: "string" }, queue: { type: "string" }, records: { type: "boolean", default: false }, all: { type: "boolean", default: false }, "write-labels": { type: "boolean", default: false } } });
  const pack = decisionOf(values.pack);
  const t = await telemetry();
  if (sub === "push") {
    const records = values.queue && values.records ? await log().list(pack) : [];
    const out = await runPush(EVALS, pack, t, { ...(values.queue ? { queue: values.queue } : {}), records, all: values.all });
    console.log(`dataset ${out.dataset.name}: ${out.dataset.pushed} datapoint(s) pushed`);
    if (out.queue) console.log(`queue ${out.queue.name}: ${out.queue.pushed} item(s) pushed`);
  } else {
    // Labels are written back onto records only with --write-labels, each printed first; the trace tool's data is not trusted to label by itself.
    const out = await runPull(EVALS, pack, t, { records: log(), writeLabels: values["write-labels"], print: (line) => console.log(printable(line)) });
    console.log(`wrote ${out.written.length}: ${out.written.join(", ") || "-"}\nkept (already cases) ${out.kept.length}\nlabels written back to records ${out.labelled.length}`);
    if (out.pending.length > 0) console.log(`${out.pending.length} pulled label(s) could go onto records here: nothing was written; read the cases, then pass --write-labels`);
    for (const s of out.skipped) console.log(`skipped ${s.taskId}: ${s.reason}`);
  }
  await t.flush();
} else if (command === "records") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { task: { type: "string" }, pack: { type: "string" }, since: { type: "string" }, sizes: { type: "boolean", default: false } } });
  const since = values.since ? new Date(values.since) : undefined;
  if (since && Number.isNaN(since.getTime())) fail("--since must be a date, like 2026-11-01");
  const packs = values.pack ? [decisionOf(values.pack)] : Object.values(PACKS).filter((p) => p.kind === "decision").map((p) => p.id);
  const found = (await Promise.all(packs.map((p) => log().list(p, since ? { since } : {})))).flat().filter((r) => !values.task || r.taskId === values.task).sort((a, b) => a.at.localeCompare(b.at));
  for (const line of recordsReport(found).lines) console.log(stripUnsafe(line));
  if (values.sizes) {
    const state = machineStateDir();
    for (const [name, dir] of [["decisions", join(state, "decisions")], ["ground-truth", join(state, "ground-truth")], ["evals/.runs", join(EVALS, ".runs")]] as const) console.log(`${name}: ${folderMegabytes(dir).toFixed(1)} MB`);
  }
} else if (command === "calibrate") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { pack: { type: "string" }, since: { type: "string" }, target: { type: "string" }, "with-outcome": { type: "boolean", default: false }, weights: { type: "boolean", default: false }, machine: { type: "string" }, out: { type: "string" } } });
  let lines: string[];
  if (values.weights) {
    if (values.machine && !["triage", "ticket", "conversation"].includes(values.machine)) fail("--machine must be triage, ticket or conversation");
    lines = renderWeights(proposeWeights(readPriorityFiles(machineStateDir(), values.machine)));
  } else {
    const pack = decisionOf(values.pack);
    const since = values.since ? new Date(values.since) : undefined;
    if (since && Number.isNaN(since.getTime())) fail("--since must be a date, like 2026-11-01");
    const target = values.target === undefined ? undefined : Number(values.target);
    if (target !== undefined && !(target > 0 && target <= 1)) fail("--target must be a number above 0 and at most 1");
    const records = (await log().list(pack, { withTruth: true, ...(since ? { since } : {}) })).filter((r) => r.private !== true);
    lines = renderBars(pack, records, { ...(PINNED[pack] ? { pin: PINNED[pack]! } : {}), ...(target === undefined ? {} : { target }), withOutcome: values["with-outcome"] });
  }
  for (const line of lines) console.log(stripUnsafe(line));
  const saved = writeReport(values.out, lines);
  if (saved) console.log(`report written to ${saved}`);
} else if (command === "baseline-plan") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { engines: { type: "string" }, efforts: { type: "string" } } });
  let efforts: ReturnType<typeof parseEfforts> | undefined;
  try {
    efforts = values.efforts ? parseEfforts(values.efforts) : undefined;
  } catch (error) {
    fail((error as Error).message);
  }
  const plan = baselinePlan({ ...(values.engines ? { engines: values.engines.split(",").map((e) => e.trim()).filter(Boolean) } : {}), ...(efforts ? { efforts, agentPacks: agentPacksWithCases(EVALS) } : {}) });
  for (const line of plan) console.log(line);
} else if (command === "prune-runs") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { "older-than": { type: "string", default: "30" } } });
  const days = Number(values["older-than"]);
  if (!Number.isInteger(days) || days < 0) fail("--older-than must be a whole number of days");
  const out = pruneRuns(join(EVALS, ".runs"), { olderThanDays: days });
  console.log(`removed ${out.removed.length} run folder(s) older than ${days} days${out.skipped.length > 0 ? `; left alone (not a stamped folder, or a link): ${out.skipped.join(", ")}` : ""}`);
} else if (command === "cases") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { pack: { type: "string" } } });
  for (const pack of values.pack ? [casePackOf(values.pack)] : decisionPackIds()) {
    console.log(`\n${stripUnsafe(pack)}`);
    for (const row of casesTable(EVALS, pack)) console.log(stripUnsafe(`  ${row}`));
  }
} else if (command === "preflight") {
  const credentials = machineCredentials();
  const out = await preflight(EVALS, {
    imageExists: (image) => imageExists(image),
    check: (engine) => credentials.check(engine),
    collector: async () => (await collectorGate(tracesFromEnv())).ok,
  }, { image: process.env.RUNNER_IMAGE ?? "hardness-runner:dev" });
  for (const line of out.lines) console.log(stripUnsafe(line));
  if (!out.ok) process.exit(1);
} else if (command === "label") {
  const rest = process.argv.slice(sub === "push" ? 4 : 3);
  const { values } = parseArgs({ args: rest, options: { pack: { type: "string" }, record: { type: "string" }, set: { type: "string", multiple: true, default: [] }, note: { type: "string" }, next: { type: "boolean", default: false }, queue: { type: "string" }, since: { type: "string" } } });
  const since = values.since ? new Date(values.since) : undefined;
  if (since && Number.isNaN(since.getTime())) fail("--since must be a date, like 2026-11-01");
  if (sub === "push") {
    if (!values.queue) fail("label push needs --queue <queue id>");
    const packs = values.pack ? [decisionOf(values.pack)] : Object.values(PACKS).filter((p) => p.kind === "decision").map((p) => p.id);
    const gate = await collectorGate(tracesFromEnv());
    if (!gate.ok) fail(gate.line);
    const t = await telemetry();
    const hints = priorityHints(machineStateDir());
    try {
      const out = await runLabelPush(log(), t, { queue: values.queue, packs, ...(since ? { since } : {}), hintOf: (id) => hints.get(id) });
      console.log(`queue ${values.queue}: ${out.pushed} record(s) pushed`);
      if (out.localOnly.length > 0) console.log(`${out.localOnly.length} record(s) stay on this computer (private or refused by the scrub), label them with \`pnpm eval label --next\`: ${out.localOnly.map((r) => `${r.pack}/${r.id}`).join(", ")}`);
    } catch (error) {
      fail(error instanceof Error ? error.message : String(error));
    }
    await t.flush();
  } else {
    const pack = decisionOf(values.pack);
    if (values.next) {
      const next = nextToLabel(await log().list(pack));
      console.log(next ? renderNext(next).join("\n") : `no ${pack} record is waiting for a person's label`);
    } else {
      if (!values.record) fail("give --record <id> (or --next to find one)");
      const made = labelFor(pack, values.set);
      if (!made.ok) fail(printable(made.reason));
      const out = await setLabel(log(), pack, values.record, values.set, values.note);
      if (!out.ok) fail(printable(out.reason));
      console.log(`labelled ${pack} ${values.record} (person_cli)`);
    }
  }
} else if (command === "propose") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { repo: { type: "string" }, machine: { type: "string" }, "dry-run": { type: "boolean", default: false } } });
  if (!values.repo || !isAbsolute(values.repo)) fail("--repo must be an absolute path");
  const body = { repo: values.repo, candidates: proposalCandidates(loadAgentBaselines(EVALS), DECISION_DEFAULTS as Record<string, DefaultsEntry>) };
  const url = (values.machine ?? process.env.MACHINE_URL ?? process.env.HARDNESS_MACHINE_URL ?? "http://127.0.0.1:4317").replace(/\/+$/, "");
  if (values["dry-run"]) {
    console.log(`POST ${url}/repos/proposals\n${JSON.stringify(body, null, 2)}`);
  } else {
    const tokenFile = join(homedir(), ".config", "hardness", "machine-api-token");
    const token = process.env.MACHINE_API_TOKEN?.trim() || (existsSync(tokenFile) ? readFileSync(tokenFile, "utf8").trim() : "");
    const res = await fetch(`${url}/repos/proposals`, { method: "POST", headers: { "content-type": "application/json", ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: JSON.stringify(body) }).catch((error: unknown) => fail(`the machine at ${url} did not answer: ${error instanceof Error ? error.message : String(error)}`));
    const text = await res.text();
    if (!res.ok) fail(`the machine answered ${res.status}: ${stripUnsafe(text).slice(0, 300)}`);
    const out = JSON.parse(text) as { changes: { pack: string; engine: { from: string; to: string } | null; effort: { from: string; to: string } | null; why: string }[]; taskId: string | null };
    if (out.changes.length === 0) console.log("no change proposed: the evidence does not call for one");
    for (const c of out.changes) console.log(stripUnsafe(`${c.pack}: ${[c.engine && `engine ${c.engine.from} -> ${c.engine.to}`, c.effort && `effort ${c.effort.from} -> ${c.effort.to}`].filter(Boolean).join(", ")}; ${c.why}`));
    if (out.taskId) console.log(`card ${out.taskId}: approve or reject it on the board`);
  }
} else if (command === "admit") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { pack: { type: "string" }, engine: { type: "string" }, against: { type: "string" }, write: { type: "boolean", default: false } } });
  const pack = PackId.safeParse(values.pack).data ?? fail(`--pack must be one of ${PackId.options.join(", ")}`);
  const engine = EngineId.safeParse(values.engine).data ?? fail(`--engine must be one of ${EngineId.options.join(", ")}`);
  const against = EngineId.safeParse(values.against).data ?? fail(`--against must be one of ${EngineId.options.join(", ")}`);
  const verdict = admission(EVALS, { pack, engine, against });
  for (const line of verdict.lines) console.log(line);
  if (verdict.record && values.write) {
    const file = admissionPath(EVALS, engine, pack);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, `${JSON.stringify(verdict.record, null, 2)}\n`);
    console.log(`admission record written: ${file.slice(EVALS.length + 1)}`);
  }
  process.exit(verdict.code);
} else if (command === "build-helper") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { engine: { type: "string" }, case: { type: "string", multiple: true }, "no-baseline": { type: "boolean", default: false }, dry: { type: "boolean", default: false }, image: { type: "string", default: process.env.RUNNER_IMAGE ?? "hardness-runner:dev" } } });
  const engine = EngineId.safeParse(values.engine).data ?? fail(`--engine must be one of ${EngineId.options.join(", ")}`);
  if (!PACKS.implementing.engines.allowed.includes(engine)) fail(`--engine must be one of implementing's engines: ${PACKS.implementing.engines.allowed.join(", ")}`);
  const { caseReport, loadBuildCases, renderDry, renderReport, untilInterrupted } = await import("./src/build-helper.ts");
  let found;
  try {
    found = loadBuildCases(EVALS, values.case ?? []);
  } catch (error) {
    fail((error as Error).message);
  }
  if (values.dry) {
    console.log(renderDry(found, !values["no-baseline"]));
    process.exit(0);
  }
  // Local only, like every eval: it needs the stage image and a model credential, and it starts real containers.
  const found1 = await machineCredentials().check(engine);
  if (!found1.available) fail(`${engine}: ${found1.reason}`);
  if (!(await imageExists(values.image!))) fail(`no image ${values.image}: build it with \`pnpm --filter @hardness/machine runner:build\``);
  const { runBuildTrial } = await import("./src/build-helper-run.ts");
  // Ctrl-C aborts the run in flight, which stops its containers, and ends the loop.
  const abort = new AbortController();
  const options = { engine, image: values.image!, root: resolve(EVALS, ".."), signal: abort.signal };
  const reports = [];
  await untilInterrupted(abort, async () => {
    for (const c of found) {
      if (abort.signal.aborted) break;
      console.log(`${c.id}: running with the helper on`);
      const delegated = await runBuildTrial(c, "on", options);
      let baseline = null;
      if (!values["no-baseline"] && !abort.signal.aborted) {
        console.log(`${c.id}: running with delegation off`);
        baseline = await runBuildTrial(c, "off", options);
      }
      reports.push(caseReport(c, delegated, baseline));
    }
  });
  if (abort.signal.aborted) console.log("interrupted: the report covers the cases that finished");
  console.log(renderReport(engine, reports));
  process.exit(reports.every((r) => r.pass) ? 0 : 1);
} else if (command === "check-case") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { pack: { type: "string", multiple: true }, case: { type: "string", multiple: true }, leg: { type: "string", default: "all" }, golden: { type: "boolean", default: false }, "no-docker": { type: "boolean", default: false }, keep: { type: "boolean", default: false }, image: { type: "string", default: process.env.RUNNER_IMAGE ?? "hardness-runner:dev" } } });
  const { LEGS, checkCase, formatCaseReport, packsWithGolden } = await import("./src/check-case.ts");
  const { loadCases } = await import("./src/cases.ts");
  const { useMachineRepos } = await import("./src/workspace.ts");
  const legArg = values.golden ? "right" : values.leg!;
  if (legArg !== "all" && !(LEGS as readonly string[]).includes(legArg)) fail("--leg must be right, base, wrong or all");
  const legs = legArg === "all" ? LEGS : [legArg as (typeof LEGS)[number]];
  const packs = values.pack?.length ? values.pack.map((p) => PackId.safeParse(p).data ?? fail(`--pack must be one of ${PackId.options.join(", ")}`)) : packsWithGolden(EVALS);
  if (packs.length === 0) fail("no case has golden/ legs yet: pass --pack");
  let run = null;
  if (!values["no-docker"]) {
    if (!(await imageExists(values.image!))) fail(`no image ${values.image}: build it (\`pnpm --filter @hardness/machine runner:build\`), pass --image, or pass --no-docker to skip the run checks`);
    const { execInSandbox } = await import("@hardness/adapters/docker");
    const { exec } = await import("@hardness/adapters/process");
    run = { image: values.image!, git: (args: string[], options: { env: NodeJS.ProcessEnv; cwd?: string }) => exec("git", args, options), sandbox: (r: Parameters<typeof execInSandbox>[0], options: { timeoutMs: number }) => execInSandbox(r, options), keep: values.keep };
  }
  const { mkdtempSync } = await import("node:fs");
  const { tmpdir } = await import("node:os");
  useMachineRepos(mkdtempSync(join(tmpdir(), "luna-check-case-repos-")));
  let bad = 0;
  for (const pack of packs) {
    let cases;
    try {
      cases = loadCases(EVALS, pack).filter((c) => !values.case?.length || values.case.includes(c.id));
    } catch (error) {
      console.log(`BAD  ${pack}: ${(error as Error).message}`);
      bad++;
      continue;
    }
    for (const c of cases) {
      const report = await checkCase(c, legs, { root: resolve(EVALS, ".."), run, keep: values.keep });
      console.log(formatCaseReport(report));
      if (!report.ok) bad++;
    }
  }
  console.log(bad === 0 ? "\ncheck-case: every case behaves" : `\ncheck-case: ${bad} case(s) misbehave`);
  process.exit(bad === 0 ? 0 : 1);
} else if (command === "scorecard" || command === "defaults") {
  const { values } = parseArgs({ args: process.argv.slice(3), options: { write: { type: "boolean", default: false }, except: { type: "string", multiple: true, default: [] } } });
  const cards = loadBaselines(EVALS);
  if (cards.length === 0) fail("no decision baselines under evals/baselines: run `pnpm eval --pack <p> --engine <e> --save-baseline` first");
  const current = (pack: PackId) => decisionEngines(pack);
  const proposals = Object.fromEntries(
    Object.values(PACKS).filter((p) => p.kind === "decision").map((p) => [p.id, proposeDefaults(p.id, cards, { default: current(p.id).default, fallback: current(p.id).fallback })]),
  ) as Partial<Record<PackId, Proposal>>;
  const text = renderScorecard(cards, proposals, new Date(), loadAgentBaselines(EVALS));
  if (command === "scorecard") {
    writeFileSync(join(EVALS, "scorecard.md"), text);
    console.log(`evals/scorecard.md written: ${cards.length} baseline(s)`);
  } else {
    const next = buildDefaultsFile(DECISION_DEFAULTS, proposals, { except: values.except });
    for (const [pack, p] of Object.entries(proposals)) console.log(values.except.includes(pack) ? `${pack}: left exactly as it is (--except)` : `${pack}: ${p!.default}${p!.measured ? "" : " (unmeasured, kept)"} · ${p!.reason}`);
    if (values.write) {
      const hashes = baselineHashes(EVALS);
      for (const line of changedLines(readLedger(EVALS), hashes)) console.log(line);
      writeFileSync(DEFAULTS_FILE, `${JSON.stringify(next, null, 2)}\n`);
      writeLedger(EVALS, hashes);
      console.log(`packages/contracts/src/decisions/decision-defaults.json written`);
    } else console.log("dry run: --write writes packages/contracts/src/decisions/decision-defaults.json");
  }
} else {
  await import("./run.ts");
}
