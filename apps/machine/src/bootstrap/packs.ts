// Packs on demand, and the decisions of the stages bound to them.
import { randomUUID } from "node:crypto";
import { homedir } from "node:os";
import { Container } from "../container.ts";
import { SANDBOX } from "@hardness/application/shared";
import { machineProjectSecrets } from "@hardness/adapters/credentials";
import { imageExists } from "@hardness/adapters/docker";
import { readCopy } from "@hardness/adapters/git";
import { PgPackRunStore } from "@hardness/adapters/persistence";
import { GuardJudge } from "@hardness/application/sandbox";
import { startGuardJudgeServer } from "@hardness/adapters/http";
import { createIssueClassifier } from "@hardness/application/agents";
import { tagged } from "@hardness/application/agents";
import { ownCalls } from "@hardness/application/agents";
import { similarCards } from "@hardness/application/planning";
import { splitDepth } from "@hardness/application/pipeline";
import { currentTask } from "@hardness/application/pipeline";
import { OVERHEAD_PACKS } from "@hardness/domain/economy";
import { mcpFactory } from "./mcp.ts";
import { buildPackRuns } from "./stages.ts";
import type { Machine } from "./machine.ts";

export async function buildPacks(m: Machine): Promise<Pick<Machine, "packRuns" | "qaImageReady" | "mcpClients" | "classifier">> {
  const { config, db, policies, telemetry, decisionLog, factProposer, economy, engineBudgets, credentials, triageSignals, planDecisions, designDecisions, buildDecisions, verifyDecisions, evidenceDecisions, shipDecisions, agentDeps } = m;
  /** Packs on demand (`POST /runs`): the stage image, each call with its own engine's credential;
   *  off only with MACHINE_AGENTS=off. Their cost counts toward the day's ceiling, which they obey. */
  /** The QA image: the design routes' audit runs in it; without it they answer 503 and the audit's runs fail. */
  const qaImageReady = await imageExists(config.runnerQaImage);
  const mcpClients = mcpFactory(config);
  const packRuns = buildPackRuns(config, {
    policies,
    // The design routes (RFC 0013): bridged design tools through the machine's MCP servers, and the QA image with the target's own credential.
    mcpFor: mcpClients.mcpFor,
    mcpUntrusted: config.mcp.untrusted,
    ...(qaImageReady ? { qaImage: config.runnerQaImage } : {}),
    qaSecrets: machineProjectSecrets(config.credentialsDir, (repoPath) => policies.settings.keyOf(repoPath), homedir()),
    ...(config.egress.enabled && agentDeps?.egress ? { egress: agentDeps.egress } : {}),
    credentials,
    sandbox: (run) => Container.get(SANDBOX).runSandbox(run),
    // The tool-call guard's judge and journal (RFC 0012): the facade is bound late, once the judge below exists. The judge's own runs get neither: they are decision packs.
    guardJudge: m.guardJudge.facade,
    readGuardCalls: (outDir) => Container.get(SANDBOX).readGuardCalls(outDir),
    // A run that reads a repo (ticket_chat) gets a throwaway copy of its tracked files, never the checkout.
    copyRepo: readCopy,
    store: new PgPackRunStore(db),
    // Read at each use: settings/machine may change the day's ceiling.
    budget: {
      get dailyUsd() {
        return m.pipeline.budget.dailyUsd;
      },
      spentTodayUsd: () => m.pipeline.spentTodayUsd(),
    },
    engineBudgets,
    telemetry,
    decisions: decisionLog,
    // The machine's own credential values are redacted from a stored context, beside the token shapes.
    secrets: m.secretsNow,
    // What the call's repository lets the machine keep: its `learning` section, by the card's repository (a call that names no card keeps the defaults).
    learning: m.learningOf,
    // A usage limit moves a call to a fallback engine, never to one whose window the pipeline holds.
    latched: () => m.pipeline.slots.latched.map((latch) => latch.owner),
  });
  // The judge exists wherever a guard can run: the policy not off for both trusts, and agents on. The factory's gate reads its answers from files, so it needs no relay.
  // It has its own PackRuns, two at once and four waiting, so a judge call never waits behind the notch's calls.
  // Only SafeAgents' guard reaches the judge over HTTP: the listener runs with the relay on. A listener that cannot bind leaves that guard without a judge, said once.
  if (packRuns && (config.sandboxPolicy.guard.trusted !== "off" || config.sandboxPolicy.guard.untrusted !== "off")) {
    const judgeRuns = buildPackRuns(config, {
      policies,
      ...(config.egress.enabled && agentDeps?.egress ? { egress: agentDeps.egress } : {}),
      credentials,
      sandbox: (run) => Container.get(SANDBOX).runSandbox(run),
      store: new PgPackRunStore(db),
      budget: {
        get dailyUsd() {
          return m.pipeline.budget.dailyUsd;
        },
        spentTodayUsd: () => m.pipeline.spentTodayUsd(),
      },
      engineBudgets,
      telemetry,
      decisions: decisionLog,
      secrets: m.secretsNow,
      learning: m.learningOf,
      latched: () => m.pipeline.slots.latched.map((latch) => latch.owner),
      max: 2,
      queue: 4,
    });
    if (judgeRuns) {
      const judge = new GuardJudge({ runs: judgeRuns });
      m.guardJudge.current = judge;
      if (config.egress.relay) {
        try {
          m.guardJudge.server = await startGuardJudgeServer({ judge, host: "0.0.0.0", port: config.guardJudgePort });
          console.log(`guard judge: listening on 0.0.0.0:${config.guardJudgePort} (a guard reaches it as host.docker.internal through the egress proxy)`);
        } catch (error) {
          console.warn(`guard judge: could not listen on port ${config.guardJudgePort}, so SafeAgents' guard runs without a judge: ${error instanceof Error ? error.message : String(error)}`);
        }
      }
    }
  }
  // The last red the card's CI stage called a real failure: its decision record and the failing job, read from the stage's own finish.
  verifyDecisions.lastRed = async (taskId) => {
    const detail = (await m.pipeline.latestStageFinish(taskId, "ci_watch"))?.detail;
    return detail?.class === "real" && typeof detail.classRecord === "string" && typeof detail.classJob === "string" ? { recordId: detail.classRecord, job: detail.classJob } : null;
  };
  // A run folder a crash left holds a client's context: never kept.
  await packRuns?.clearLeftovers();
  /** Intake's first read of a new issue: triage_signals on Jev through the same PackRuns, recorded
   *  as the `intake` client. Without a Jev credential it answers nothing and intake runs as before. */
  const classifier = packRuns ? createIssueClassifier({ runs: ownCalls(packRuns) }) : null;
  if (classifier) triageSignals.classify = (issue, _repoPath, options) => classifier.classify(issue, options);
  if (packRuns) planDecisions.decide = async (pack, plan) => tagged(await ownCalls(packRuns).run({ pack, context: { plan }, stage: "plan" }, "plan"));
  if (packRuns) planDecisions.size.decide = async (size) => tagged(await ownCalls(packRuns).run({ pack: "size_estimate", context: { size }, stage: "plan" }, "plan"));
  // The split exit: the decomposer (an agent pack with no tools) and split_check run through PackRuns as the plan stage's own client; the card's depth is read off its chain of splits.
  if (packRuns) planDecisions.split.decompose = async (split) => (await ownCalls(packRuns).run({ pack: "decompose", context: { split }, stage: "plan" }, "plan")).answer as Record<string, unknown>;
  if (packRuns) planDecisions.split.check = async (split) => tagged(await ownCalls(packRuns).run({ pack: "split_check", context: { split }, stage: "plan" }, "plan"));
  // The size prompt's similar cards: closed cards with a counted diff that the card's own audience may see, nearest first.
  planDecisions.size.similar = async (task, card) => similarCards({ ...card, repo: task.repoPath }, await m.pipeline.closedSized(task), { now: new Date(), lookbackDays: (await policies.for(task.repoPath)).factory.dedup.lookback_days });
  planDecisions.split.depthOf = (task) => splitDepth((id) => m.pipeline.get(id).catch(() => null), task, () => m.ticketMachine.originHops(task));
  planDecisions.split.via = (task) => m.pipeline.splitVia(task);
  if (packRuns) verifyDecisions.decide = async (pack, check) => tagged(await ownCalls(packRuns).run({ pack, context: { check }, stage: "verify" }, "verify"));
  if (packRuns) evidenceDecisions.decide = async (evidence) => tagged(await ownCalls(packRuns).run({ pack: "evidence_format", context: { evidence }, stage: "evidence" }, "evidence"));
  if (packRuns) shipDecisions.decide = async (pack, ship) => tagged(await ownCalls(packRuns).run({ pack, context: { ship }, stage: "ship" }, "ship"));
  buildDecisions.budget = (taskId) => m.pipeline.buildBudgetState(taskId);
  buildDecisions.latched = () => m.pipeline.slots.latched.map((latch) => latch.owner);
  designDecisions.budget = (taskId) => m.pipeline.designBudgetState(taskId);
  designDecisions.cardOff = (taskId) => m.pipeline.designCardOff(taskId);
  designDecisions.waived = (taskId) => m.pipeline.designWaived(taskId);
  designDecisions.picked = (taskId) => m.pipeline.helperPicked(taskId);
  if (packRuns)
    buildDecisions.decide = async (pack, check, repoPath) => {
      const out = await ownCalls(packRuns).run({ pack, context: { check }, stage: "build" }, "build");
      // The loop guard's judge and redirect writer are the economy's own cost: a ledger line beside the work's. A pack run's tokens are the runtime's own count; a run on a runtime that reports none keeps only its cost in dollars.
      if (repoPath && OVERHEAD_PACKS.includes(pack)) void economy.recordOverhead({ repoPath, runId: out.recordId ?? randomUUID(), pack, cardId: currentTask() ?? "", tokens: out.usage.tokens ?? null, costUsd: out.usage.costUsd });
      return tagged(out);
    };
  // The proposer runs as an on-demand pack with no tools; the economy records its cost as overhead and validates what it answers.
  if (packRuns) factProposer.run = async (propose) => {
    const out = await ownCalls(packRuns).run({ pack: "fact_propose", context: { propose } }, "economy");
    return { answer: out.answer, runId: out.recordId ?? randomUUID(), costUsd: out.usage.costUsd, tokens: out.usage.tokens ?? null };
  };
  return { packRuns, qaImageReady, mcpClients, classifier };
}
