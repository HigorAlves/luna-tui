// Every Slack workspace (the hub), its drafts and the Conversation Machine.
import { boundFetch } from "@hardness/adapters/settings";
import { PgDraftStore } from "@hardness/adapters/persistence";
import { createSlack } from "@hardness/adapters/slack";
import { INTAKE_CLIENT } from "@hardness/application/agents";
import { ConversationActions } from "@hardness/application/slack";
import { ConversationDrafter } from "@hardness/application/slack";
import { ConversationDrafts } from "@hardness/application/slack";
import { enrichConversation } from "@hardness/application/slack";
import { ConversationMachine } from "@hardness/application/slack";
import { ConversationTruth } from "@hardness/application/agents";
import { ownCalls } from "@hardness/application/agents";
import { repoDocs } from "@hardness/application/slack";
import type { InboxParts, SlackCredentials, SlackHubOptions } from "@hardness/application/slack";
import type { LegacySlackConfig, SlackSettingsPort } from "@hardness/application/slack";
import { createSlackTriager } from "@hardness/application/slack";
import { ThreadReplies } from "@hardness/application/slack";
import { columnOf } from "@hardness/contracts";
import { SLACK_HOST } from "@hardness/domain/projects";
import { evidenceView } from "@hardness/domain/slack";
import { slackRef } from "@hardness/domain/slack";
import { pgSlackStores, slackArea } from "./areas/slack.ts";
import { later } from "./later.ts";
import type { Machine } from "./machine.ts";
import { repliesAllowed } from "./replies.ts";

/** 1st, 2nd, 3rd, 4th, 11th, 21st. */
const ordinal = (n: number): string => {
  const tens = n % 100;
  const suffix = tens >= 11 && tens <= 13 ? "th" : ({ 1: "st", 2: "nd", 3: "rd" } as Record<number, string>)[n % 10] ?? "th";
  return `${n}${suffix}`;
};

const PROBLEMS = { unauthorized: "Slack refused the token", missing_scope: "the token misses a scope Slack asks for", unreachable: "Slack could not be reached", rate_limited: "Slack limits the rate of calls" } as const;

/** The credential store's Slack part. What a call said is kept of the secret it was made with alone (`noteIdentity`, `note`). */
export function slackCredentials(m: Pick<Machine, "serviceCredentials">): SlackCredentials {
  const all = () => m.serviceCredentials.all().filter((c) => c.kind === "slack");
  return {
    list: async () =>
      all()
        .filter((c) => c.secrets.userToken || c.secrets.botToken)
        .map((c) => {
          const known = c.identity && "teamId" in c.identity ? c.identity : null;
          return { id: c.id, source: c.source, userToken: c.secrets.userToken ?? null, appToken: c.secrets.appToken ?? null, botToken: c.secrets.botToken ?? null, identity: known ? { ...known, url: "" } : null };
        }),
    onChange: (listener) => m.serviceCredentials.onChange(({ kind }) => (kind === "slack" ? listener() : undefined)),
    report: async (id, result) => {
      const credential = all().find((c) => c.id === id);
      if (!credential) return;
      if ("identity" in result) {
        const { teamId, teamName, userId, userName } = result.identity;
        // Told again only when it is news: a note is a change, and a change asks every credential again.
        if (JSON.stringify(credential.identity) === JSON.stringify({ teamId, teamName, userId, userName }) && credential.problem === null) return;
        await m.serviceCredentials.noteIdentity(credential, { teamId, teamName, userId, userName });
        return;
      }
      if (result.problem === "identity_taken" || credential.problem?.code === result.problem) return;
      await m.serviceCredentials.note(credential, { problem: { code: result.problem, message: PROBLEMS[result.problem] } });
    },
  };
}

export function buildSlack(m: Machine): Pick<Machine, "slack" | "slackStore" | "conversationDrafts" | "triager"> {
  const { config, db, policies, decisionTruth, github, bus, agentDeps, channelClaims, pulls, repoMap } = m;
  const stores = pgSlackStores(db);
  const conversationDrafts = new ConversationDrafts(new PgDraftStore(db), { expiryHours: (channel) => channelClaims.configOf(channel).conversation.draft_expiry_hours });
  const triager = agentDeps ? createSlackTriager({ ...agentDeps, store: stores.all }) : null;
  const doFetch = boundFetch({ hosts: [SLACK_HOST, `.${SLACK_HOST}`], redirects: "answer", ...m.seams });

  /** One workspace's inbox, beyond what the hub gives it: the conversation chain asks that workspace's own port. */
  const inbox: SlackHubOptions["inbox"] = ({ workspace, slack, claims, isVip }): InboxParts => {
    const conversationMachine = (): ConversationMachine => {
      if (!m.packRuns) throw new Error("agents are off: the conversation machine has no model to ask");
      return new ConversationMachine({
        enrich: (row) =>
          enrichConversation(
            row,
            {
              userInfo: (id) => slack.userInfo(id),
              isVip,
              candidates: (repo, source) => m.pipeline.ticketCandidates(repo, source),
              claimedCandidates: (repo) => m.pipeline.claimedRepoCandidates(repo),
              claimedBy: (channel, of) => ((of ?? workspace) === workspace ? claims.repoOf(channel) : null),
            },
            new Date(),
          ),
        decide: async (context) => ownCalls(m.packRuns!).run({ pack: "conversation_assess", context: { conversation: context } }, INTAKE_CLIENT),
        decideRelation: async (context) => ownCalls(m.packRuns!).run({ pack: "conversation_relation", context: { conversation: context } }, INTAKE_CLIENT),
        config: (channel) => claims.configOf(channel),
      });
    };
    return {
      onTriaged: (row) => m.questionnaireJob?.fromSlack(row),
      triager,
      findTask: (id) => m.pipeline.get(id).catch(() => null),
      linkPr: (refs) => {
        for (const ref of refs) {
          const pr = pulls.find(ref.repo, ref.number);
          if (pr) return { repo: pr.repo, number: pr.number, split: pr.split };
        }
        return null;
      },
      createTask: (input) => m.pipeline.createTask(input),
      // A person's tap that makes a card of a message is screened first. The screen is built later, in `tickets.ts`, so it is read at call time.
      screen: { screen: (ticket, repoPath) => m.ticketScreen.screen(ticket, repoPath) },
      resolveRepo: (slug) => repoMap.resolve(slug),
      // Read when a workspace's inbox starts: settings/machine may change it.
      retentionDays: config.retentionDays,
      // The Conversation Machine's chain: only where agents are on (the triager exists); the pack runs through `packRuns`, built later.
      ...(triager ? { assessor: { assess: (row) => conversationMachine().assess(row) } } : {}),
      truth: new ConversationTruth(config.stateDir, decisionTruth, () => new Date(), async (thread) => {
        const ref = slackRef(thread);
        const repo = ref && (ref.workspace ?? workspace) === workspace ? claims.repoOf(ref.channel) : null;
        return !repo || m.repoKeepsTruth(repo);
      }),
      drafts: conversationDrafts,
      // The one address a draft about a card may hold whole, read where the drafter reads it.
      cardAddress: (id) => m.pipeline.prLinkOf(id),
      // The reply draft: one `conversation_reply` run over the card's state, its evidence and the docs, all as data.
      drafter: new ConversationDrafter({
        card: async (id) => {
          const task = await m.pipeline.get(id).catch(() => null);
          if (!task) return null;
          // The PR address is read where Ship reads it (the last shipping run); the evidence goes through the allowlist.
          // The board column, the word people see on the board; an escalated card stays in the column of the stage it resumes at.
          return { state: columnOf(task.state, task.resumeTo, task.session), title: task.title, pr: await m.pipeline.prLinkOf(id), evidence: evidenceView(task.evidence) };
        },
        rank: async (id) => {
          const list = await m.backlog.list();
          const at = list.findIndex((i) => i.id === id);
          return at < 0 ? null : `it ranks ${ordinal(at + 1)} of ${list.length}`;
        },
        docs: (repo, text) => repoDocs(repo, text),
        tone: (channel, isPrivate) => conversationDrafts.recentEdits(channel, isPrivate),
        run: async (context) => {
          if (!m.packRuns) throw new Error("agents are off: no model to draft the reply");
          const out = await ownCalls(m.packRuns).run({ pack: "conversation_reply", context: { conversation: context } }, INTAKE_CLIENT);
          return out.answer as { reply: string; confidence: number };
        },
      }),
      // The relation's action: attach, bump, add. `backlog` is read when a conversation is assessed, never before.
      actions: new ConversationActions({
        attachThread: (cardId, thread) => m.pipeline.attachThread(cardId, thread),
        bump: async (id) => void (await m.backlog.bump(id)),
        unbump: (id) => m.backlog.unbump(id),
        addCandidate: async (input) => {
          const added = await m.backlog.upsertFromSource(input, { createIfMissing: true });
          if (!added) throw new Error("the backlog did not take the candidate");
          return { id: added.id };
        },
        linkedTo: (id) => stores.all.itemsLinkedTo(id),
        // The same screen as the tap's. It is read at call time, because `tickets.ts` builds it later.
        screen: { screen: (ticket, repoPath) => m.ticketScreen.screen(ticket, repoPath) },
      }),
    };
  };

  const port = m.settings.port("slack");
  const settings: SlackSettingsPort = {
    // `MACHINE_SLACK_INBOX=off` keeps the loops off whatever the settings say.
    read: async () => port.read().then((area) => ({ ...area, enabled: area.enabled && config.slackInbox.enabled })),
    write: (values, rev) => port.write(values, rev),
    onChange: (listener) => port.onChange(listener),
  };
  const { slackInbox: was } = config;
  const legacy: LegacySlackConfig = {
    rulesPath: was.rulesPath, markRead: was.markRead, scope: was.scope, intervalSeconds: Math.round(was.intervalMs / 1000), digestAt: was.digestAt,
    statusChannel: config.statusReport.slackChannel, incidentChannel: config.incidents.slackChannel, botChannel: config.slack?.channel ?? null,
  };
  const slack = slackArea({
    stores,
    stateDir: config.stateDir,
    decisions: m.decisionLog,
    complianceDrafts: later(() => m.compliance.drafts),
    incidents: later(() => m.incidentJob),
    credentials: slackCredentials(m),
    settings,
    legacy,
    // Read at each retention pass: settings/machine may change it.
    get retentionDays() {
      return config.retentionDays;
    },
    claims: channelClaims,
    inbox,
    client: (token) => createSlack(token, { fetch: doFetch }),
    publish: (snapshot) => bus.publish({ type: "slack.items", snapshot }),
    changed: (workspace) => bus.publish({ type: "slack.changed", workspace }),
  });
  const { hub } = slack;
  // Outbound updates of a card (status, questions, the shipped summary) wait as drafts on the thread it came from; the machine posts by itself only
  // for a repository whose luna.yaml sets `conversation.auto: on`. Built here, once the store and the drafts exist.
  m.replies = new ThreadReplies({
    pipeline: m.pipeline,
    github,
    enabled: config.threadReplies,
    allowed: repliesAllowed(m),
    slackOn: () => hub.enabled,
    slack: () => {
      const bot = hub.bot();
      return bot && { ...bot, fetch: doFetch };
    },
    senderFor: (workspace) => hub.senderFor(workspace),
    drafts: conversationDrafts,
    store: stores.all,
    autoOf: async (task) => (task.repoPath ? (await policies.for(task.repoPath)).factory.conversation.auto === "on" : false),
    claimedBy: (channel, workspace) => hub.claimedBy(channel, workspace),
  });
  return { slack, slackStore: stores.all, conversationDrafts, triager };
}
