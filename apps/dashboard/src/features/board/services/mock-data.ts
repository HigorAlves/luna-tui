import { STAGES } from "../lib/stages"
import type { Actor, Board, FoundRepo, StageId, Task, TimelineStage } from "../types"

/** The board as luna-notch draws it (the canvas's tasks, the notch's rules and states). Replaced by the API later. */

const YOU: Actor = { kind: "you", name: "You", initials: "HA" }
const CLAUDE: Actor = { kind: "agent", name: "Claude Code", initials: "CC" }
const CODEX: Actor = { kind: "agent", name: "Codex", initials: "CX" }

const ORDER: StageId[] = STAGES.map((s) => s.id)

/** A plain history for tasks the canvas doesn't detail: each stage up to the current one, then what comes next. */
function simpleTimeline(stage: StageId, created: string): TimelineStage[] {
  const at = ORDER.indexOf(stage)
  return ORDER.filter((s) => s !== "done" || stage === "done").map((s, i) => ({
    stage: s,
    when: i === 0 ? created : i < at ? "earlier" : i === at ? "now" : "next",
    status: i < at ? "past" : i === at ? "now" : "next",
    ...(i === 0 ? { summary: { actor: YOU, text: "Created" } } : {}),
  }))
}

function task(t: Partial<Task> & Pick<Task, "id" | "title" | "stage" | "projectId">): Task {
  return {
    state: "idle",
    priority: "none",
    type: "task",
    labels: [],
    criteria: [],
    subtasks: [],
    activity: [],
    runs: [],
    changes: [],
    timeline: simpleTimeline(t.stage, "Mon 14:20"),
    createdAt: "Mon 14:20",
    updatedAt: "today",
    ...t,
  }
}

const criteria = (n: number, done = 0) =>
  Array.from({ length: n }, (_, i) => ({ id: `c${i + 1}`, text: `Criterion ${i + 1}`, done: i < done }))

/** LUNA-45 is the canvas's worked example: the inspector, the full page and the timeline all draw it. */
const HOOK_STATE: Task = task({
  id: "LUNA-45",
  title: "Hook state hardening",
  stage: "build",
  state: "working",
  projectId: "luna-notch",
  priority: "urgent",
  type: "bug",
  labels: ["hooks", "notch"],
  estimate: "3h",
  spent: "1h 10m",
  due: "Today, 23:59",
  dueSoon: true,
  planned: "Today 10:00 – 11:30",
  line: "Claude Code · Edit HookServer.swift · 3/5",
  description:
    "When the user answers a permission prompt in the terminal, the notch card stays until clicked. The held hook must let go as soon as the prompt is settled elsewhere, and a Stop with background tasks shouldn't read as Finished.",
  criteria: [
    { id: "c1", text: "Terminal Yes closes the notch card", done: true, note: "passed in Verify" },
    { id: "c2", text: "Terminal No closes it too", done: true },
    { id: "c3", text: 'Background tasks show as "Waiting on 2 background tasks"', done: true },
    { id: "c4", text: "Stale cards are put away after the session ends", done: false },
  ],
  subtasks: [
    { id: "s1", text: "Trace PermissionRequest to PostToolUse", done: true },
    { id: "s2", text: "Release on SessionEnd", done: false },
    { id: "s3", text: "Bump the mod to 0.5.0", done: false },
  ],
  agent: {
    label: "Working",
    phase: "phase 3 of 5, implement",
    step: "Edit HookServer.swift",
    elapsed: "18m",
    spentUsd: 1.42,
    budgetUsd: 5,
    progress: 0.6,
  },
  jira: { key: "PLAT-412", status: "In progress" },
  engine: "Opus 5.5",
  repeat: "Does not repeat",
  branch: "bug/PLAT-412",
  runsOn: "Opus 5.5 · High · Standard",
  harness: "The project's recipe",
  activity: [
    { id: "a1", actor: CLAUDE, text: "finished phase 2, tests written: 4 failing as expected", at: "10:24", kind: "event" },
    { id: "a2", actor: YOU, text: "set priority to Urgent and started the run", at: "10:06", kind: "event" },
    { id: "a3", actor: YOU, text: "Keep the hook held until the terminal settles it, not on a timer.", at: "Tue 16:02", kind: "comment" },
    { id: "a4", actor: CLAUDE, text: "plan v2: release on SessionEnd as well as PostToolUse", at: "Tue 15:40", kind: "event" },
    { id: "a5", actor: YOU, text: "sent the plan back: what about background tasks?", at: "Tue 11:20", kind: "comment" },
  ],
  runs: [
    { id: "r2", label: "Run 2", harness: "Claude Code", model: "Opus 5.5 · High", status: "running", startedAt: "Wed 10:06", duration: "18m", costUsd: 1.42 },
    { id: "r1", label: "Run 1 · triage", harness: "Claude Code", model: "Sonnet 5.5 · Medium", status: "finished", startedAt: "Tue 09:40", duration: "12m", costUsd: 0.31 },
  ],
  changes: [
    { path: "Sources/Hooks/HookServer.swift", added: 84, removed: 21 },
    { path: "Sources/Notch/NotchCard.swift", added: 12, removed: 4 },
    { path: "Tests/HookRoutingTests.swift", added: 96, removed: 0 },
  ],
  timeline: [
    { stage: "intake", duration: "28m", when: "Tue 09:12", status: "past", summary: { actor: YOU, text: "Captured from the notch · linked to PLAT-412" } },
    {
      stage: "triage",
      duration: "6h 25m",
      when: "Tue 09:40",
      status: "past",
      summary: { actor: CLAUDE, text: "4 criteria, 3h, 1 question · plan sent back once" },
      waitedOnYou: "5h 37m waiting on you",
    },
    { stage: "approved", duration: "18h", when: "Tue 16:05", status: "past", summary: { actor: YOU, text: "Your Approve, plan v2 · waited for Start overnight" } },
    {
      stage: "build",
      duration: "18m of 4h",
      when: "Wed 10:06",
      status: "now",
      events: [
        { at: "10:06", actor: YOU, text: "Started run 2 · PLAT-412 to In Progress" },
        { at: "10:12", actor: CLAUDE, text: "Phase 1, plan: done" },
        { at: "10:24", actor: CLAUDE, text: "Phase 2, tests: 4 failing as expected" },
        { at: "now", actor: CLAUDE, text: "Phase 3 of 5, implement", now: true },
      ],
    },
    { stage: "verify", when: "when the PR is found", status: "next" },
    { stage: "evidence", when: "next", status: "next" },
    { stage: "ship", when: "next", status: "next" },
    { stage: "done", when: "next", status: "next" },
  ],
  timeSplit: {
    total: "1d 1h",
    since: "since Tue 09:12",
    parts: [
      { kind: "agents", label: "agents 53m", share: 0.035 },
      { kind: "you", label: "on you 5h 37m", share: 0.225 },
      { kind: "waiting", label: "waiting for Start 18h", share: 0.72 },
      { kind: "other", label: "other", share: 0.02 },
    ],
  },
  clocks: [
    { label: "In Build", value: "18m of 4h" },
    { label: "Created → done", value: "1d 1h of 3d" },
  ],
  createdAt: "Tue 09:12",
  updatedAt: "10:24",
})

const OPEN: Task[] = [
  task({ id: "LUNA-51", title: "Notch sometimes stays open after a terminal answer", stage: "intake", projectId: "luna-notch", type: "bug", rolledOver: 1 }),
  task({ id: "LUNA-52", title: "Dark DMG background for the beta", stage: "intake", projectId: "site" }),
  task({ id: "PAN-8", title: "Warm agent pool size setting", stage: "intake", projectId: "pandacode", type: "feature" }),
  task({
    id: "LUNA-48",
    title: "Board: fixed stages",
    stage: "triage",
    state: "approval",
    projectId: "luna-notch",
    priority: "high",
    type: "feature",
    estimate: "3h",
    criteria: criteria(4),
    approvesAt: "10:57",
  }),
  task({
    id: "LUNA-49",
    title: "Biscuit's greeting and drop moments",
    stage: "triage",
    state: "working",
    projectId: "luna-notch",
    line: "Claude Code · writing criteria",
    unread: true,
    agent: { label: "Working", phase: "writing criteria", step: "Read the brief", elapsed: "4m", spentUsd: 0.08, budgetUsd: 5, progress: 0.3 },
  }),
  task({
    id: "LUNA-47",
    title: "Session window redesign",
    stage: "approved",
    state: "ready",
    projectId: "luna-notch",
    type: "feature",
    estimate: "1d",
    criteria: criteria(6),
    approvedByLuna: "10:42",
    startLine: "Approved's prompt · Claude Code",
  }),
  task({
    id: "PAN-6",
    title: "Steering queue shows who it waits for",
    stage: "approved",
    state: "ready",
    projectId: "pandacode",
    estimate: "2h",
    startLine: "Approved's prompt · Codex",
  }),
  HOOK_STATE,
  task({
    id: "LUNA-44",
    title: "Codex in the assistant",
    stage: "build",
    state: "waiting",
    projectId: "luna-notch",
    type: "feature",
    ask: "Wants to run xcodebuild test",
    line: "Codex · wants to run xcodebuild test",
    clock: { text: "52m of 1h", tone: "warn" },
    agent: { label: "Waiting on you", phase: "phase 2 of 4, tests", step: "Run xcodebuild test", elapsed: "42m", spentUsd: 0.9, budgetUsd: 5, progress: 0.45 },
    activity: [{ id: "a1", actor: CODEX, text: "asks to run xcodebuild test -only-testing:AssistantTests", at: "10:31", kind: "event" }],
  }),
  task({
    id: "LUNA-43",
    title: "Usage: realpath for gone transcripts",
    stage: "verify",
    state: "checks-failing",
    projectId: "luna-notch",
    type: "bug",
    checksFailing: 2,
    github: "checks-failing",
    pr: { number: 28, status: "CI" },
    line: "PR #28",
  }),
  task({
    id: "LUNA-42",
    title: "Multi-select question cards",
    stage: "evidence",
    state: "evidence",
    projectId: "luna-notch",
    type: "feature",
    criteria: criteria(4, 4),
  }),
  task({
    id: "LUNA-40",
    title: "Claude control protocol",
    stage: "ship",
    state: "ready-to-merge",
    projectId: "luna-notch",
    priority: "urgent",
    pr: { number: 27, status: "Ready to merge" },
    github: "ready-to-merge",
    line: "PR #27",
  }),
  task({
    id: "LUNA-41",
    title: "Hook state: let go on a terminal answer",
    stage: "ship",
    state: "idle",
    projectId: "luna-notch",
    pr: { number: 29, status: "Review asked" },
    github: "review-asked",
    line: "PR #29",
  }),
]

const DONE: Task[] = [
  "Sparkle appcast for the beta channel",
  "Settings: harness picker",
  "Notch: drop animation on finish",
  "Quiet hours for agent pings",
  "Usage chart per project",
  "Jira import keeps the reporter",
  "Fix double notch on wake",
  "Templates in quick add",
  "Session rename from the header",
  "GitHub accounts: token sign-in",
  "Board sync after sleep",
  "Shortcut to capture (⌃⌥Q)",
].map((title, i) =>
  task({
    id: `LUNA-${28 + i}`,
    title,
    stage: "done",
    projectId: i % 4 === 3 ? "pandacode" : "luna-notch",
    // The first five fall inside the Done window ("This week"); the rest show under "All".
    doneAt: new Date(Date.now() - (i < 5 ? i + 1 : 10 + i) * 86_400_000).toISOString(),
  }),
)

export const MOCK_BOARD: Board = {
  stages: STAGES,
  tasks: [...OPEN, ...DONE],
  projects: [
    { id: "luna-notch", name: "luna-notch", color: "#7C6CF0", folder: "~/Developer/projects/luna-notch", status: "10 open · 2 running · 2 waiting" },
    {
      id: "pandacode",
      name: "pandacode",
      color: "#2E9E8F",
      folder: "~/Developer/projects/pandacode",
      status: "2 open",
      skipsTriage: true,
      skipsEvidence: true,
    },
    { id: "site", name: "site", color: "#E0803A", folder: null, status: "1 open · no folder" },
  ],
  // The notch's built-in views; saved views are added after them. "Waiting on you" is the Inbox now.
  views: [
    { id: "everything", name: "Everything", icon: "everything" },
    { id: "agents", name: "Agents working", icon: "agents" },
    { id: "due", name: "Due soon", icon: "due" },
  ],
  templates: [{ id: "release-notes", name: "Weekly release notes", estimate: "30m" }],
}

/** New project → repos found on this machine (canvas: Repo discovery). */
export const MOCK_FOUND_REPOS: FoundRepo[] = [
  { name: "luna-tui", group: "projects", remote: "HigorAlves/luna-tui", branch: "main", lastCommit: "2h ago" },
  { name: "orc", group: "projects", remote: "HigorAlves/orc", branch: "main", lastCommit: "1d ago" },
  { name: "commitcv", group: "projects", branch: "main", lastCommit: "3 w ago" },
  { name: "workbench", group: "projects", lastCommit: "2 mo ago" },
  { name: "luna-notch", group: "projects", lastCommit: "1h ago", alreadyProject: true },
  { name: "pandacode", group: "projects", lastCommit: "5h ago", alreadyProject: true },
  { name: "backend", group: "itafest", remote: "itafest/backend", branch: "develop", lastCommit: "4d ago" },
  { name: "frontend", group: "itafest", remote: "itafest/frontend", branch: "develop", lastCommit: "4d ago" },
]
