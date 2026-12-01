// The Slack inbox, its drafts and the Conversation Machine.
import { PgDraftStore } from "../adapters/persistence/slack-drafts.ts";
import { PgSlackStore } from "../adapters/persistence/slack-store.ts";
import { INTAKE_CLIENT } from "../application/classify.ts";
import { ConversationActions } from "../application/conversation-actions.ts";
import { ConversationDrafter } from "../application/conversation-draft.ts";
import { ConversationDrafts } from "../application/conversation-drafts.ts";
import { enrichConversation } from "../application/conversation-enrich.ts";
import { ConversationMachine } from "../application/conversation-machine.ts";
import { ConversationTruth } from "../application/conversation-truth.ts";
import { ownCalls } from "../application/pack-runs.ts";
import { repoDocs } from "../application/repo-docs.ts";
import { SlackInbox } from "../application/slack-inbox.ts";
import { SlackSender } from "../application/slack-send.ts";
import { createSlackTriager } from "../application/stages/slack-triage-runner.ts";
import { ThreadReplies } from "../application/threads.ts";
import { evidenceView } from "../domain/conversation-evidence.ts";
import { botThread, repliesAllowed } from "./replies.ts";
import type { Machine } from "./machine.ts";

export function buildSlack(m: Machine): Pick<Machine, "slackStore" | "slackSender" | "conversationDrafts" | "triager" | "slackInbox"> {
  const { config, db, policies, decisionTruth, github, bus, slackApi, agentDeps, channelClaims, pulls } = m;
  const slackStore = new PgSlackStore(db);
  const slackSender = new SlackSender(slackApi);
  const conversationDrafts = new ConversationDrafts(new PgDraftStore(db), { expiryHours: (channel) => channelClaims.configOf(channel).conversation.draft_expiry_hours });
  const triager = agentDeps ? createSlackTriager({ ...agentDeps, store: slackStore }) : null;
  const slackInbox = new SlackInbox({
    onTriaged: (row) => m.questionnaireJob?.fromSlack(row),
    slack: slackApi,
    sender: slackSender,
    digest: config.slackInbox.digestAt !== null,
    triager,
    store: slackStore,
    intervalMs: config.slackInbox.intervalMs,
    publish: (snapshot) => bus.publish({ type: "slack.items", snapshot }),
    findTask: (id) => m.pipeline.get(id).catch(() => null),
    linkPr: (refs) => {
      for (const ref of refs) {
        const pr = pulls.find(ref.repo, ref.number);
        if (pr) return { repo: pr.repo, number: pr.number, split: pr.split };
      }
      return null;
    },
    createTask: (input) => m.pipeline.createTask(input),
    markRead: config.slackInbox.markRead,
    rulesPath: config.slackInbox.rulesPath,
    get socketToken() {
      return m.live.appToken();
    },
    retentionDays: config.retentionDays,
    scope: config.slackInbox.scope,
    claims: channelClaims,
    // The Conversation Machine's chain: only where agents are on (the triager exists); the pack runs through `packRuns`, built below.
    ...(triager ? { assessor: { assess: (row) => conversationMachine().assess(row) } } : {}),
    truth: new ConversationTruth(config.stateDir, decisionTruth, () => new Date(), async (thread) => {
      const repo = channelClaims.repoOf(thread.split(":")[0] ?? "");
      return !repo || m.repoKeepsTruth(repo);
    }),
    drafts: conversationDrafts,
    // The one address a draft about a card may hold whole, read where the drafter reads it.
    cardAddress: (id) => m.pipeline.prLinkOf(id),
    // The reply draft: one `conversation_reply` run over the card's state, its evidence and the docs, all as data. Built lazily: `packRuns` is below.
    drafter: new ConversationDrafter({
      card: async (id) => {
        const task = await m.pipeline.get(id).catch(() => null);
        if (!task) return null;
        // The PR address is read where Ship reads it (the last shipping run); the evidence goes through the allowlist.
        return { state: task.state.replace(/_/g, " "), title: task.title, pr: await m.pipeline.prLinkOf(id), evidence: evidenceView(task.evidence) };
      },
      rank: async (id) => {
        const list = await m.backlog.list();
        const at = list.findIndex((i) => i.id === id);
        return at < 0 ? null : `it ranks ${at + 1} of ${list.length}`;
      },
      docs: (repo, text) => repoDocs(repo, text),
      tone: (channel, isPrivate) => conversationDrafts.recentEdits(channel, isPrivate),
      run: async (context) => {
        if (!m.packRuns) throw new Error("agents are off: no model to draft the reply");
        const out = await ownCalls(m.packRuns).run({ pack: "conversation_reply", context: { conversation: context } }, INTAKE_CLIENT);
        return out.answer as { reply: string; confidence: number };
      },
    }),
    // The relation's action: attach, bump, add. `backlog` is built below; it is read when a conversation is assessed, never before.
    actions: new ConversationActions({
      attachThread: (cardId, thread) => m.pipeline.attachThread(cardId, thread),
      bump: async (id) => void (await m.backlog.bump(id)),
      unbump: (id) => m.backlog.unbump(id),
      addCandidate: async (input) => {
        const added = await m.backlog.upsertFromSource(input, { createIfMissing: true });
        if (!added) throw new Error("the backlog did not take the candidate");
        return { id: added.id };
      },
      linkedTo: (id) => slackStore.itemsLinkedTo(id),
    }),
  });
  // Built stopped: nothing is triaged before its loop starts, though a person refreshes the list of an area that is off.
  slackInbox.stop();
  // Outbound updates of a card (status, questions, the shipped summary) wait as drafts on the thread it came from; the machine posts by itself only
  // for a repository whose luna.yaml sets `conversation.auto: on`. Built here, once the store and the drafts exist.
  m.replies = new ThreadReplies({
    pipeline: m.pipeline,
    github,
    enabled: config.threadReplies,
    allowed: repliesAllowed(m),
    get slack() {
      return botThread(m);
    },
    sender: slackSender,
    slackPort: () => (m.live.has("slack") ? slackApi : null),
    drafts: conversationDrafts,
    store: slackStore,
    autoOf: async (task) => (task.repoPath ? (await policies.for(task.repoPath)).factory.conversation.auto === "on" : false),
    claimedBy: (channel) => channelClaims.repoOf(channel),
  });
  const conversationMachine = (): ConversationMachine => {
    if (!m.packRuns) throw new Error("agents are off: the conversation machine has no model to ask");
    return new ConversationMachine({
      enrich: (row) =>
        enrichConversation(
          row,
          {
            userInfo: (id) => slackApi.userInfo(id),
            isVip: (author) => slackInbox.isVip(author),
            candidates: (repo, source) => m.pipeline.ticketCandidates(repo, source),
            claimedCandidates: (repo) => m.pipeline.claimedRepoCandidates(repo),
            claimedBy: (channel) => channelClaims.repoOf(channel),
          },
          new Date(),
        ),
      decide: async (context) => ownCalls(m.packRuns!).run({ pack: "conversation_assess", context: { conversation: context } }, INTAKE_CLIENT),
      decideRelation: async (context) => ownCalls(m.packRuns!).run({ pack: "conversation_relation", context: { conversation: context } }, INTAKE_CLIENT),
      config: (channel) => channelClaims.configOf(channel),
    });
  };
  return { slackStore, slackSender, conversationDrafts, triager, slackInbox };
}
