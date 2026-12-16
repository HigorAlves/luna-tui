// The pipeline and what listens to it: the event stream, the replies on a card's thread, the Jira sync and the clocks.
import { readFile, readdir } from "node:fs/promises";
import { ENTITY_NAMES, FACTORY_DEFAULTS, SlackSettings, patchSlackSettings } from "@hardness/contracts";
import { removeRunNetwork } from "@hardness/adapters/docker";
import { sweepRunSecrets } from "@hardness/adapters/docker";
import { basename, join } from "node:path";
import { ensurePrClone } from "@hardness/adapters/git";
import { commitsSince, headCommit, originSlugOf } from "@hardness/adapters/git";
import { parseSince } from "@hardness/adapters/http";
import { toEvent, toTask } from "@hardness/adapters/http";
import { streamChangeLog } from "@hardness/adapters/persistence";
import { registerEntity } from "@hardness/adapters/persistence";
import { PgTicketStore } from "@hardness/adapters/persistence";
import { computeMetrics } from "@hardness/adapters/persistence";
import { exec } from "@hardness/adapters/process";
import { ChannelClaims } from "@hardness/application/slack";
import { INTAKE_CLIENT } from "@hardness/application/agents";
import { uniqueRepoForProject } from "@hardness/application/pipeline";
import { candidateRepos } from "@hardness/application/planning";
import { priorityTruth, escalationTruthWriter, evidenceFeedbackWriter, groundTruthWriter, writeTruthFile } from "@hardness/application/agents";
import type { DedupAnswer } from "@hardness/application/github";
import { expireKept } from "@hardness/application/sandbox";
import { ownCalls } from "@hardness/application/agents";
import { Pipeline } from "@hardness/application/pipeline";
import { GIT, SANDBOX } from "@hardness/application/shared";
import { Container } from "../container.ts";
import { repoRefs } from "@hardness/application/projects";
import { inboxValues } from "@hardness/application/inbox";
import { dockerValues } from "@hardness/application/ops";
import { githubValues } from "@hardness/application/github";
import { jiraValues } from "@hardness/application/jira";
import { moveJiraRepo, moveJiraRepos } from "@hardness/application/jira";
import { Planner, sourceLookups, ticketOfText } from "@hardness/application/tickets";
import { backfillProjects } from "@hardness/application/projects";
import { ProjectDirectory } from "@hardness/application/projects";
import { plannerSettingsOf, plannerValues } from "@hardness/application/tickets";
import { shippedStream } from "@hardness/application/ship";
import { SlaClocks } from "@hardness/application/inbox";
import { ThreadReplies } from "@hardness/application/slack";
import type { EventRow } from "@hardness/domain/tasks";
import { GITHUB_HOST } from "@hardness/domain/projects";
import { repoKindOf } from "@hardness/domain/pipeline";
import { ticketStores } from "./areas/tickets.ts";
import { buildJira } from "./jira.ts";
import { slackItemId } from "@hardness/domain/slack";
import { repliesAllowed } from "./replies.ts";
import type { Machine } from "./machine.ts";

/** Sets `pipeline`, `replies`, `jira` and `slaClocks` on the machine as it goes: what it recovers is already streamed and answered by them. */
export async function buildPipeline(m: Machine): Promise<Pick<Machine, "channelClaims" | "serialize" | "ticketStores" | "projectDirectory" | "repoActive" | "checkoutOf" | "addressedRepos" | "repoRefs">> {
  const { config, db, policies, telemetry, decisionTruth, github, bus, watcher, factProposer, economy, graph, raiseAlert, engineBudgets, buildDecisions, repoMap, agentDeps, shipGateProbe, runnerFor } = m;

  const METRICS_DEBOUNCE_MS = 2_000;
  /** The supervisor pass: orphans escalated, paused timers re-armed, free slots filled. */
  const SUPERVISOR_MS = 30_000;
  let metricsTimer: NodeJS.Timeout | undefined;

  /** Streams fresh 7d metrics once after a burst of transitions, so the board need not poll. */
  function scheduleMetrics(): void {
    if (metricsTimer) return;
    metricsTimer = setTimeout(() => {
      metricsTimer = undefined;
      m.pipeline
        .spentTodayUsd()
        .then((spentTodayUsd) =>
          computeMetrics(db, { since: parseSince("7d"), slots: m.pipeline.slots, budget: { ...m.pipeline.budget, spentTodayUsd } }),
        )
        .then((metrics) => bus.publish({ type: "task.metrics", metrics }))
        .catch((error: unknown) => console.error("could not publish metrics", error));
    }, METRICS_DEBOUNCE_MS);
    metricsTimer.unref();
  }


  /** The events that change what a ticket's card shows without moving its state: what the running stage does, what the Ship watch waits for, Build's step. */
  const CARD_FACT_KINDS: ReadonlySet<string> = new Set(["stage.activity", "stage.ship_waiting", "stage.slice.committed", "stage.slice.green", "stage.slice.red"]);

  /** Streams each logged event, plus the whole task whenever its state (or its Jira link), or what its card shows, may have changed. */
  function publish(event: EventRow): void {
    bus.publish({ type: "task.event", event: toEvent(event) });
    const shipped = shippedStream(event);
    if (shipped) bus.publish(shipped);
    void m.replies.handle(event);
    m.jira.onEvent(event);
    if (event.kind === "transition" || event.kind === "task.created" || event.kind === "approval.partial" || event.kind.startsWith("jira.") || CARD_FACT_KINDS.has(event.kind)) {
      // One catch for the whole chain: a read inside the callback (usage, SLA, glance) that fails is logged, never an unhandled rejection.
      m.pipeline
        .get(event.taskId)
        .then(async (task) =>
          bus.publish({ type: "task.updated", task: toTask(task, await m.pipeline.taskUsage(task.id), await m.slaClocks.for(task), await m.pipeline.glance(task.id), m.pipeline.budgetOf(task)), seq: Number(task.seq) }))
        .catch((error: unknown) => console.error("could not publish task update", error));
    }
    if (event.kind === "transition") scheduleMetrics();
  }

  /** The channels each known repository claims in `conversation.channels`: what makes a channel opted in without a board watch. */
  const channelClaims = new ChannelClaims(
    async () => [...Object.values(config.repoMap), ...(await repoMap.remembered())],
    async (repoPath) => {
      const { factory } = await policies.for(repoPath);
      return { conversation: factory.conversation, scoring: factory.scoring };
    },
  );

  m.settings.define("planner", plannerValues);
  m.settings.define("jira", jiraValues);
  m.settings.define("inbox", inboxValues);
  m.settings.define("docker", dockerValues);
  m.settings.define("github", githubValues);
  m.settings.define("slack", { read: (values) => (SlackSettings.safeParse(values).data ?? values) as Record<string, unknown>, patch: (current, part) => patchSlackSettings(SlackSettings.parse(current), part) });
  const stores = ticketStores({ db, changes: streamChangeLog(), settings: async () => plannerSettingsOf(m.settings.get("planner").values) });
  for (const entity of ENTITY_NAMES) registerEntity(db, entity, (manager, ids) => stores.planner.values(manager, entity, ids));
  const { repoAddressOf } = m;
  const checkoutOf = async (repo: string): Promise<string | null> => (repo.toLowerCase().startsWith(`${GITHUB_HOST}/`) ? repoMap.resolve(repo.slice(GITHUB_HOST.length + 1)) : null);
  // Once: settings/jira's per-repository mapping moves into each project's own settings, before anything reads a policy.
  const moveDeps = { port: m.settings.port("jira"), settings: policies.settings, checkoutOf };
  // A luna.yaml imported later (a repository cloned or its file written after boot) takes the entry that waited for it.
  policies.settings.onImported((key) => moveJiraRepo(moveDeps, key).then(() => undefined));
  await moveJiraRepos(moveDeps);
  const addressedRepos = async () => {
    const paths = [...new Set([...Object.values(config.repoMap), ...(await repoMap.remembered())])];
    return (await Promise.all(paths.map(async (path) => ({ path, repo: await repoAddressOf(path).catch(() => null) })))).flatMap(({ path, repo }) => (repo ? [{ path, repo }] : []));
  };

  const projectDirectory = new ProjectDirectory(new Planner(stores.planner));
  /** Whether the project of a checkout is on; a checkout with no known repository is. */
  const repoActive = async (repoPath: string | null): Promise<boolean> => {
    const repo = repoPath ? await repoAddressOf(repoPath).catch(() => null) : null;
    return repo ? projectDirectory.isActive(repo) : true;
  };
  // Once: the tickets that have a repository and no project (made before a ticket took its repository's project) join it.
  await backfillProjects({ store: stores.planner, directory: projectDirectory });

  m.pipeline = new Pipeline(runnerFor, {
    ...stores.pipelineOptions,
    // A part of a ticket in another repository reads its dependency's open PR (Pipeline.dependencyChanges).
    dependencyDiff: async (repoPath, number) => {
      const repo = await repoAddressOf(repoPath).catch(() => null);
      return repo ? github.prDiff(repo.split("/").slice(-2).join("/"), number) : "";
    },
    store: stores.tasks,
    git: Container.get(GIT),
    sandbox: Container.get(SANDBOX),
    checkoutOf,
    repoOf: repoAddressOf,
    repoActive,
    // A ticket that has a repository belongs to its project: the one there is, or one made from the address.
    projectOf: (repo) => projectDirectory.projectOf(repo),
    economy,
    // A card archived as closed whose PR GitHub says is open: the PR's own state (open, not merged), and its workspace made again at the PR's head.
    restoreCard: {
      prOpen: async (pr) => {
        const slug = "slugOf" in pr ? pr.slugOf : await originSlugOf(pr.repoPath);
        if (!slug) return false;
        const state = await github.prMerged(slug, pr.number);
        return state.state === "open" && !state.merged;
      },
      seed: async (task) => {
        const path = join(config.worktreesDir, basename(task.repoPath!), task.branch!.replaceAll("/", "-"));
        await ensurePrClone(task.repoPath!, task.branch!, path);
        return { path, branch: task.branch! };
      },
    },
    // The second line of the ticket safety screen: the pipeline makes no card from a source whose ticket the screen holds.
    // A card made from a ticket that a person released runs untrusted, whatever made it.
    ...sourceLookups(new PgTicketStore(db)),
    // The screen reads the text of a Luna Notch ticket, of a session ticket and of a tracker source that a client sent. The screen is built later, in `tickets.ts`, so it is read at call time.
    screenText: ({ key, title, description }) => m.ticketScreen.screen(ticketOfText({ key, title, description }), null),
    proposer: factProposer,
    // A card that came from a ticket is split into child tickets, created only after a person approves the split gate (never by a clock or a retry).
    splitTickets: {
      knows: (task) => m.ticketMachine.ticketOfCard(task),
      create: (task, children, gateId, floor) => m.ticketMachine.ticketOfCard(task).then(async (origin) => {
        if (!origin) throw new Error("the card's ticket is not known to the Ticket Machine");
        return m.ticketMachine.splitChildren(origin.key, children, { id: gateId, floor });
      }),
    },
    // A resumed or closed card ends its kept sandbox: the extra folders go, the clone and its kept ref stay.
    releaseKept: async (taskId) => void (await expireKept({ stateDir: config.stateDir, keepHours: FACTORY_DEFAULTS.sandbox.keep_hours, taskId })),
    onEvent: publish,
    // The outside-approver rule reads CODEOWNERS through the code graph port and nothing a model wrote.
    owners: (repoPath, paths) => graph.owners(repoPath, paths),
    // Context setup: by script, through the ports. The history ports and the map are read at call time (they are built below).
    ...(config.publicUrl ? { publicBoardUrl: config.publicUrl } : {}),
    knownRepos: async () => [...Object.values(config.repoMap), ...(await repoMap.remembered())],
    // Intake's duplicate check: one `intake_dedup` call through the packs-on-demand runner, and the backlog as it is at that moment (both read at call time: they are built below).
    dedup: {
      decide: async (context) => {
        if (!m.packRuns) throw new Error("agents are off: no duplicate check");
        const { answer, recordId } = await ownCalls(m.packRuns).run({ pack: "intake_dedup", context: { dedup: context } }, INTAKE_CLIENT);
        return { answer: answer as DedupAnswer, ...(recordId ? { recordId } : {}) };
      },
      backlog: {
        list: async () => (await m.backlog.list()).map((e) => ({ id: e.id, title: e.title, text: e.text, repo: e.repo, sources: e.sources })),
        bump: async (id) => void (await m.backlog.bump(id)),
        unbump: async (id) => m.backlog.unbump(id),
      },
    },
    contextSetup: {
      resolveRepo: (slug) => repoMap.resolve(slug),
      channelRepo: (channel) => channelClaims.repoOf(channel),
      // The project's repository is the one known checkout whose own luna.yaml names it; a channel has no such source and stays unresolved.
      projectRepo: async (project) => uniqueRepoForProject(project, [...Object.values(config.repoMap), ...(await repoMap.remembered())], async (repoPath) => (await policies.for(repoPath)).jira?.project ?? null),
      configProject: async (repoPath) => (await policies.for(repoPath)).jira?.project ?? null,
      owners: async (repoPath, text) => {
        const located = await graph.locate(repoPath, text);
        return [...new Set((located?.owners ?? []).flatMap((entry) => entry.owners))];
      },
      history: async (source) => {
        // A private conversation's text goes to no card: nothing is fetched for it.
        if (source.kind === "slack") {
          const conversation = await m.slackStore.item(slackItemId(source.workspace, source.channel, source.ts)).catch(() => null);
          if (conversation?.conversation?.private || (conversation && conversation.channel.kind !== "channel") || (!conversation && /^[DG]/.test(source.channel))) return [];
          return (await m.slack.hub.portOf(source.workspace ?? null).replies(source.channel, source.ts, "0")).map((m) => ({ author: m.user, text: m.text, at: m.ts }));
        }
        if (source.kind === "jira") return m.jira.history(source);
        if (source.kind === "github") return (await github.listPrComments(source.repo, source.number)).map((c) => ({ author: c.author, text: c.body, at: null }));
        return [];
      },
    },
    maxConcurrentTasks: config.maxConcurrentTasks,
    maxPerRepo: config.maxPerRepo,
    maxPerStage: config.maxPerStage,
    budget: { taskUsd: config.taskBudgetUsd, dailyUsd: config.dailyBudgetUsd },
    restartPolicy: config.restartPolicy,
    closeDeps: { git: Container.get(GIT), exec, worktreeRemove: true, watcher, github },
    sweepRunSecrets: (keep) => sweepRunSecrets(config.stateDir, keep),
    removeRunNetwork: (container) => removeRunNetwork(container),
    // A merged card's retro: the truth file, and the graph misses its Build Report also declared (never written into prompts or rules).
    retroOutputs: {
      stateDir: config.stateDir,
      facts: m.retroFactsFor,
      graph,
      declaredFiles: async (taskId) => {
        const answer = (await m.pipeline.latestStageFinish(taskId, "implementing"))?.detail?.answer as { outOfMap?: Array<{ path?: unknown }> } | undefined;
        return (answer?.outOfMap ?? []).flatMap((o) => (typeof o?.path === "string" ? [o.path] : []));
      },
    },
    priorityTruth: (entry) => priorityTruth(config.stateDir, entry),
    truthKept: async (task) => !task.repoPath || (await policies.for(task.repoPath)).factory.learning.truth,
    ...(config.groundTruth ? { designTruth: (_task: unknown, name: string, body: object) => writeTruthFile(config.stateDir, "design_parity", name, body) } : {}),
    ...(config.groundTruth ? { evidenceFeedback: evidenceFeedbackWriter(config.stateDir), groundTruth: groundTruthWriter(config.stateDir), escalationTruth: escalationTruthWriter(config.stateDir), commitsSince, headOf: headCommit } : {}),
    truth: decisionTruth,
    ...(shipGateProbe ? { shipGateProbe, shipProbeMs: config.shipPoll.intervalMs } : {}),
    escalationDecide: buildDecisions,
    // settings/jira over each luna.yaml.
    policies: { for: (repoPath) => m.jira.mapping.for(repoPath) },
    // Whether a repository has settings, and where the setup gate's approval is saved: the database, never a file.
    settings: policies.settings,
    // The queue's usage windows go by the engine each stage really runs on, credential fallback included.
    ...(agentDeps ? { credentials: agentDeps.credentials } : {}),
    jiraSites: () => m.jira.siteNames(),
    onAlert: raiseAlert,
    engineBudgets,
    telemetry,
  });
  /** Replies in the thread each task came from, on the moments that matter. */
  // Until Slack is there (`slack.ts`): on the issues alone.
  m.replies = new ThreadReplies({ pipeline: m.pipeline, github, enabled: config.threadReplies, allowed: repliesAllowed(m) });
  Object.assign(m, { checkoutOf });
  /** Moves the linked Jira issue as the task moves, and everything else of Jira. */
  m.jira = buildJira(m);
  // A ticket whose Jira project spans several repositories is planned across them (candidate-repos.ts).
  const mapping = m.jira.mapping;
  m.planDecisions.repos = {
    candidates: candidateRepos({
      reposOf: (site, project) => mapping.reposOf(site, project),
      checkoutOf: (repo) => checkoutOf(repo.split("/").length === 2 ? `${GITHUB_HOST}/${repo}` : repo),
      folders: async (path) =>
        (await readdir(path, { withFileTypes: true }))
          .filter((d) => d.isDirectory() && !d.name.startsWith(".") && d.name !== "node_modules")
          .map((d) => d.name)
          .sort(),
      // What the repository is built with, from its root, so the planner can tell the backend from the frontend (GATHERAPP-6).
      kind: async (path) => {
        const files = (await readdir(path, { withFileTypes: true })).filter((d) => d.isFile()).map((d) => d.name);
        const read = (name: string) => readFile(join(path, name), "utf8").catch(() => "");
        const python = files.some((f) => ["pyproject.toml", "requirements.txt", "setup.py", "Pipfile"].includes(f)) ? (await Promise.all(["pyproject.toml", "requirements.txt", "setup.py", "Pipfile"].map(read))).join("\n") : null;
        return repoKindOf({ files, packageJson: files.includes("package.json") ? await read("package.json") : null, python });
      },
    }),
  };
  // The same candidates move a card triage finds out of scope for its repository, instead of archiving it.
  const repos = m.planDecisions.repos;
  m.pipeline.setReroute({ candidates: async (task) => (await repos.candidates(task)).map((c) => ({ slug: c.slug, path: c.path })) });
  /** The ticket clocks, computed whenever a task is serialized. */
  // Read at each use: settings/machine may change them.
  const slaDefaults = {
    get gate() {
      return config.sla.gateSecs;
    },
    get cycle() {
      return config.sla.cycleSecs;
    },
  };
  m.slaClocks = new SlaClocks({ pipeline: m.pipeline, defaults: slaDefaults });
  // settings/machine changed (its values are already over the config, `live.ts`): the slots and the ceilings take them at once.
  m.settings.onChange(({ area }) => {
    if (area !== "machine") return;
    m.pipeline.setSlots(config.maxConcurrentTasks);
    m.pipeline.setLimits({ maxPerRepo: config.maxPerRepo, taskUsd: config.taskBudgetUsd, dailyUsd: config.dailyBudgetUsd, shipProbeMs: config.shipPoll.intervalMs });
  });
  const recovered = await m.pipeline.recover();
  if (recovered > 0) console.log(`escalated ${recovered} task(s) left mid-stage by the last run`);
  m.pipeline.startSupervisor(SUPERVISOR_MS);
  const serialize: Machine["serialize"] = async (row) => toTask(row, await m.pipeline.taskUsage(row.id), await m.slaClocks.for(row), await m.pipeline.glance(row.id), m.pipeline.budgetOf(row));
  return { channelClaims, serialize, ticketStores: stores, projectDirectory, repoActive, checkoutOf, addressedRepos, repoRefs: repoRefs({ resolve: (slug) => repoMap.resolve(slug), originOf: originSlugOf }) };
}
