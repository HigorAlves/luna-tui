import { KanbanProvider } from "@hardness/ui/components/kanban"
import { TooltipProvider } from "@hardness/ui/components/tooltip"
import { fireEvent, render, screen, within } from "@testing-library/react"
import { afterEach, describe, expect, it, vi } from "vitest"
import { DEFAULT_DISPLAY, type DisplaySettings } from "../../../lib/display"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Project, Task } from "../../../types"
import { TaskCard } from "../../task-card"
import { spyActions } from "./card-test-helpers"

const reduced = vi.hoisted(() => ({ value: false }))
vi.mock("@/shared/hooks/use-reduced-motion", () => ({ useReducedMotion: () => reduced.value }))

const base = MOCK_BOARD.tasks.find((t) => t.stage === "intake") as Task
const project: Project = { id: "p", name: "luna-notch", color: "#7C5CFF", folder: "~/x", status: "" }

interface Setup {
  display?: Partial<DisplaySettings>
  project?: Project | undefined
  selected?: boolean
  focused?: boolean
}

function setup(over: Partial<Task>, opts: Setup = {}) {
  const task: Task = {
    ...base,
    id: "LUNA-1",
    title: "A title",
    priority: "none",
    state: "idle",
    stage: "intake",
    projectId: "p",
    type: "task",
    labels: [],
    criteria: [],
    subtasks: [],
    runs: [],
    estimate: undefined,
    planned: undefined,
    due: undefined,
    dueSoon: undefined,
    line: undefined,
    agent: undefined,
    ask: undefined,
    pr: undefined,
    github: undefined,
    engine: undefined,
    clock: undefined,
    budgetPaused: undefined,
    approvesAt: undefined,
    approvedByLuna: undefined,
    waitingOver: undefined,
    rolledOver: undefined,
    unread: undefined,
    startLine: undefined,
    branch: undefined,
    ...over,
  }
  const actions = spyActions()
  const onPress = vi.fn()
  const display = { ...DEFAULT_DISPLAY, ...opts.display }
  const view = render(
    <TooltipProvider>
      <KanbanProvider value={[{ id: task.id, name: task.title, column: task.stage }]} columns={[{ id: task.stage, name: task.stage }]}>
        <TaskCard
          task={task}
          project={"project" in opts ? opts.project : project}
          display={display}
          actions={actions}
          onPress={onPress}
          selected={opts.selected}
          focused={opts.focused}
        />
      </KanbanProvider>
    </TooltipProvider>,
  )
  return { task, actions, onPress, ...view }
}

const chips = () => Array.from(document.querySelectorAll("[data-chip]")).map((c) => c.textContent)
const card = () => document.querySelector("[data-kanban-card]") as HTMLElement

afterEach(() => {
  reduced.value = false
})

describe("TaskCard top row and title", () => {
  it("shows the priority glyph, the id and the project dot", () => {
    setup({ priority: "urgent" })
    expect(screen.getByRole("img", { name: "Urgent" })).toBeInTheDocument()
    expect(screen.getByText("LUNA-1")).toBeInTheDocument()
    expect(document.querySelector("[data-slot=project-dot], [aria-hidden=true][style*='background']")).not.toBeNull()
  })

  it("leaves the id and the project out when Display turns them off", () => {
    setup({ priority: "high" }, { display: { onCards: ["priority"] } })
    expect(screen.queryByText("LUNA-1")).not.toBeInTheDocument()
    expect(document.querySelector("[style*='background']")).toBeNull()
    expect(screen.getByRole("img", { name: "High" })).toBeInTheDocument()
  })

  it("has no top row without an id, a project, a priority or Start", () => {
    setup({ projectId: "" }, { display: { onCards: [] }, project: undefined })
    expect(document.querySelector("[data-slot=card-top]")).toBeNull()
  })

  it("a title is up to three lines, and strikes through in Done", () => {
    setup({ stage: "done" })
    const title = screen.getByText("A title")
    expect(title).toHaveClass("line-clamp-3")
    expect(title).toHaveClass("line-through")
  })

  it("opens through onPress, and the press reports the modifier keys", () => {
    const { onPress } = setup({})
    fireEvent.click(screen.getByText("A title"), { shiftKey: true })
    expect(onPress).toHaveBeenCalledTimes(1)
    expect(onPress.mock.calls[0][0].shiftKey).toBe(true)
  })
})

describe("TaskCard Start", () => {
  it("shows Start only in Approved with a folder, and Start does not open the card", () => {
    const { actions, onPress, task } = setup({ stage: "approved", state: "ready", startLine: "Approved's prompt · Claude Code" })
    fireEvent.click(screen.getByRole("button", { name: "Start" }))
    expect(actions.start).toHaveBeenCalledWith(task)
    expect(onPress).not.toHaveBeenCalled()
    expect(screen.getByText("Approved's prompt · Claude Code")).toBeInTheDocument()
  })

  it("no Start in other stages", () => {
    setup({ stage: "build", state: "idle" })
    expect(screen.queryByRole("button", { name: "Start" })).not.toBeInTheDocument()
  })

  it("no Start when the project has no folder", () => {
    setup({ stage: "approved", state: "ready" }, { project: { ...project, folder: null } })
    expect(screen.queryByRole("button", { name: "Start" })).not.toBeInTheDocument()
  })

  it("the start line gives way to the now line", () => {
    setup({ stage: "approved", state: "ready", startLine: "Approved's prompt · Claude Code", approvedByLuna: "10:42" })
    expect(screen.queryByText("Approved's prompt · Claude Code")).not.toBeInTheDocument()
    expect(screen.getByText("Approved by Luna · 10:42")).toBeInTheDocument()
  })
})

describe("TaskCard now line", () => {
  it("run line first", () => {
    setup({ stage: "build", state: "working", line: "Claude Code · Edit HookServer.swift · 3/5", approvesAt: "10:57" })
    expect(screen.getByText("Claude Code · Edit HookServer.swift · 3/5")).toBeInTheDocument()
  })

  it("approves itself in Triage", () => {
    setup({ stage: "triage", state: "approval", approvesAt: "10:57", criteria: [{ id: "c", text: "x", done: false }] })
    expect(screen.getByText("Approves itself at 10:57")).toBeInTheDocument()
  })

  it("ready for approval needs a Triage card with criteria", () => {
    setup({ stage: "triage", state: "approval", criteria: [{ id: "c", text: "x", done: false }] })
    expect(screen.getByText("Ready for your approval")).toBeInTheDocument()
  })

  it("PR number, with CI running in Verify", () => {
    setup({ stage: "verify", pr: { number: 28, status: "running" } })
    expect(screen.getByText("PR #28 · CI running")).toBeInTheDocument()
  })

  it("PR number alone outside Verify", () => {
    setup({ stage: "ship", pr: { number: 28, status: "running" } })
    expect(screen.getByText("PR #28")).toBeInTheDocument()
  })

  it("is hidden when Display turns Runs on cards off", () => {
    setup({ stage: "ship", pr: { number: 28, status: "ok" } }, { display: { runsOnCards: false } })
    expect(screen.queryByText("PR #28")).not.toBeInTheDocument()
  })

  it("the PR line is left out when Display drops PR", () => {
    setup({ stage: "ship", pr: { number: 28, status: "ok" } }, { display: { onCards: ["id"] } })
    expect(screen.queryByText("PR #28")).not.toBeInTheDocument()
  })

  it("a waiting line is amber, and an unread dot follows it", () => {
    setup({ stage: "build", state: "waiting", line: "Codex · wants to run xcodebuild test", unread: true })
    expect(screen.getByText("Codex · wants to run xcodebuild test")).toHaveClass("text-state-approval-text")
    expect(screen.getByLabelText("New in the session")).toBeInTheDocument()
  })

  it("clicking the line opens the session, not the card", () => {
    const { actions, onPress, task } = setup({ stage: "build", state: "working", line: "Claude Code · Edit" })
    fireEvent.click(screen.getByText("Claude Code · Edit"))
    expect(actions.openSession).toHaveBeenCalledWith(task)
    expect(onPress).not.toHaveBeenCalled()
  })
})

describe("TaskCard phase bar and frames", () => {
  it("working: a phase bar, and the beam runs around the card", () => {
    setup({ stage: "build", state: "working", agent: { label: "Working", phase: "phase 3 of 5", step: "Edit", elapsed: "1m", spentUsd: 1, budgetUsd: 5, progress: 0.6 } })
    expect(screen.getByRole("progressbar")).toHaveAttribute("aria-valuenow", "60")
    expect(document.querySelector("[data-slot=working-beam]")).not.toBeNull()
  })

  it("working under Reduce Motion: a still 1.5px ring instead of the beam", () => {
    reduced.value = true
    setup({ stage: "build", state: "working" })
    expect(document.querySelector("[data-slot=working-beam]")).toBeNull()
    expect(card().className).toContain("ring-state-working")
  })

  it("only a working card has the beam", () => {
    setup({ stage: "approved", state: "ready" })
    expect(document.querySelector("[data-slot=working-beam]")).toBeNull()
  })

  it("waiting: an amber frame and the tab, with black text", () => {
    setup({ stage: "build", state: "waiting", ask: "Wants to run xcodebuild" })
    expect(card().className).toContain("ring-state-approval")
    expect(card().className).toContain("mt-2")
    const tab = screen.getByText("Waiting on you")
    expect(tab).toHaveClass("bg-state-approval")
    expect(tab).toHaveClass("text-black/85")
  })

  it("waiting past the gate: red frame and 'Over · waiting on you'", () => {
    setup({ stage: "build", state: "waiting", waitingOver: true })
    expect(card().className).toContain("ring-state-error")
    expect(screen.getByText("Over · waiting on you")).toHaveClass("bg-state-error")
  })

  it("GitHub attention is a chip, never a frame", () => {
    setup({ stage: "verify", github: "checks-failing" })
    expect(card().className).not.toMatch(/ring-state/)
  })

  it("selected or focused: an accent ring", () => {
    setup({}, { selected: true })
    expect(card().className).toContain("outline-primary")
  })
})

describe("TaskCard chips", () => {
  it("come in the notch's order, with their tones", () => {
    setup(
      {
        stage: "build",
        state: "idle",
        engine: "Opus 5.5",
        budgetPaused: { text: "$5.10 of $5 · paused", raiseTo: "$10" },
        clock: { text: "Build 3h 20m of 4h", tone: "warn" },
        criteria: [{ id: "c", text: "x", done: false }],
        planned: "Today 14:00 – 14:45",
        estimate: "45m",
        due: "Today, 23:59",
        dueSoon: true,
        type: "bug",
        github: "conflicts",
        labels: ["hooks", "ui"],
        subtasks: [
          { id: "s", text: "a", done: true },
          { id: "t", text: "b", done: false },
        ],
        rolledOver: 1,
        branch: "bug/PLAT-412",
        runs: [{ id: "r", label: "r", harness: "Claude Code", model: "Opus 5.5 · High", status: "running", startedAt: "", duration: "", costUsd: 1.42 }],
        updatedAt: "5m ago",
      },
      { display: { onCards: ["id", "project", "labels", "estimate", "pr", "type", "agent", "branch", "effort", "updated"], cost: true } },
    )
    expect(chips()).toEqual([
      "Opus 5.5",
      "$5.10 of $5 · paused",
      "Build 3h 20m of 4h",
      "1 criteria",
      "14:00 · 45m",
      "Due today",
      "bug",
      "Conflicts",
      "hooks",
      "ui",
      "1/2",
      "Rolled over",
      "bug/PLAT-412",
      "High",
      "5m ago",
      "Claude Code",
      "$1.42",
    ])
  })

  it("tones: bad, warn, good and plain", () => {
    setup({ stage: "verify", github: "checks-failing", rolledOver: 1 })
    expect(screen.getByText("Checks failing")).toHaveClass("bg-state-error/15")
    expect(screen.getByText("Rolled over")).toHaveClass("bg-state-approval/15")
  })

  it("every GitHub chip", () => {
    for (const [github, text, cls] of [
      ["changes-asked", "Changes asked", "bg-state-approval/15"],
      ["ready-to-merge", "Ready to merge", "bg-state-finished/15"],
      ["review-asked", "Review asked", "bg-foreground/5"],
    ] as const) {
      const { unmount } = setup({ stage: "ship", github })
      expect(screen.getByText(text)).toHaveClass(cls)
      unmount()
    }
  })

  it("Evidence counts the criteria met", () => {
    setup({
      stage: "evidence",
      criteria: [
        { id: "a", text: "a", done: true },
        { id: "b", text: "b", done: false },
        { id: "c", text: "c", done: true },
      ],
    })
    expect(chips()).toContain("2/3 criteria")
  })

  it("shows at most three labels", () => {
    setup({ labels: ["a", "b", "c", "d"] })
    expect(chips()).toEqual(["a", "b", "c"])
  })

  it("the clock reads bad when over", () => {
    setup({ stage: "build", clock: { text: "over by 1h 10m", tone: "bad" } })
    expect(screen.getByText("over by 1h 10m")).toHaveClass("bg-state-error/15")
  })

  it("no cost chip unless Display says so", () => {
    setup({ runs: [{ id: "r", label: "r", harness: "Claude Code", model: "x", status: "finished", startedAt: "", duration: "", costUsd: 1.42 }] })
    expect(chips()).not.toContain("$1.42")
  })
})

describe("TaskCard action row", () => {
  it("waiting: Allow and Deny", () => {
    const { actions, task, onPress } = setup({ stage: "build", state: "waiting" })
    fireEvent.click(screen.getByRole("button", { name: "Allow" }))
    fireEvent.click(screen.getByRole("button", { name: "Deny" }))
    expect(actions.answer).toHaveBeenNthCalledWith(1, task, "allow")
    expect(actions.answer).toHaveBeenNthCalledWith(2, task, "deny")
    expect(onPress).not.toHaveBeenCalled()
  })

  it("approvable: Approve and, with criteria, Edit criteria", () => {
    const { actions, task } = setup({ stage: "triage", state: "approval", criteria: [{ id: "c", text: "x", done: false }] })
    fireEvent.click(screen.getByRole("button", { name: "Approve" }))
    expect(actions.approve).toHaveBeenCalledWith(task)
    fireEvent.click(screen.getByRole("button", { name: "Edit criteria" }))
    expect(actions.openCard).toHaveBeenCalledWith(task)
    expect(screen.queryByRole("button", { name: "Hold" })).not.toBeInTheDocument()
  })

  it("Hold appears while auto-approval counts down", () => {
    const { actions, task } = setup({ stage: "triage", state: "approval", approvesAt: "10:57" })
    fireEvent.click(screen.getByRole("button", { name: "Hold" }))
    expect(actions.hold).toHaveBeenCalledWith(task)
  })

  it("no Approve while an agent works the card", () => {
    setup({ stage: "triage", state: "working" })
    expect(screen.queryByRole("button", { name: "Approve" })).not.toBeInTheDocument()
  })

  it("Approve from Intake when the project skips Triage", () => {
    setup({ stage: "intake" }, { project: { ...project, skipsTriage: true } })
    expect(screen.getByRole("button", { name: "Approve" })).toBeInTheDocument()
  })

  it("Evidence: Looks right", () => {
    const { actions, task } = setup({ stage: "evidence", state: "evidence" })
    fireEvent.click(screen.getByRole("button", { name: "Looks right" }))
    expect(actions.looksRight).toHaveBeenCalledWith(task)
  })

  it("Luna approved it: Undo", () => {
    const { actions, task } = setup({ stage: "approved", state: "ready", approvedByLuna: "10:42" })
    fireEvent.click(screen.getByRole("button", { name: "Undo" }))
    expect(actions.undoApprove).toHaveBeenCalledWith(task)
  })

  it("paused for budget: Raise to $X and go on", () => {
    const { actions, task } = setup({ stage: "build", budgetPaused: { text: "$5.10 of $5 · paused", raiseTo: "$7.50" } })
    fireEvent.click(screen.getByRole("button", { name: "Raise to $7.50 and go on" }))
    expect(actions.raise).toHaveBeenCalledWith(task)
  })

  it("none applies: no action row", () => {
    setup({ stage: "build", state: "idle" })
    expect(document.querySelector("[data-slot=card-actions]")).toBeNull()
  })
})

describe("TaskCard hover pill", () => {
  it("start, session and PR icons, each labelled", () => {
    const { actions, task } = setup({
      stage: "approved",
      state: "ready",
      pr: { number: 3, status: "ok" },
      runs: [{ id: "r", label: "r", harness: "Claude Code", model: "x", status: "finished", startedAt: "", duration: "", costUsd: 0 }],
    })
    const pill = within(document.querySelector("[data-slot=card-pill]") as HTMLElement)
    fireEvent.click(pill.getByRole("button", { name: "Start this task" }))
    fireEvent.click(pill.getByRole("button", { name: "Open session" }))
    fireEvent.click(pill.getByRole("button", { name: "Open pull request" }))
    expect(actions.start).toHaveBeenCalledWith(task)
    expect(actions.openSession).toHaveBeenCalledWith(task)
    expect(actions.openPullRequest).toHaveBeenCalledWith(task)
  })

  it("no start icon while a session is live, and none outside Approved", () => {
    setup({ stage: "build", state: "working", runs: [{ id: "r", label: "r", harness: "Claude Code", model: "x", status: "running", startedAt: "", duration: "", costUsd: 0 }] })
    expect(screen.queryByRole("button", { name: "Start this task" })).not.toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Open session" })).toBeInTheDocument()
  })

  it("no pill when nothing applies", () => {
    setup({ stage: "intake" })
    expect(document.querySelector("[data-slot=card-pill]")).toBeNull()
  })
})

// BoardCardView.swift: the frame is stroked inside the card (strokeBorder, 2pt), the tab sits half over its top
// edge (x 10, y −8) with 4pt corners, and the card's own stroke and plain chips are the label colour at 8% / 5%
// (SwiftUI's `Color.primary`), not the accent.
describe("TaskCard as the notch draws it", () => {
  it("waiting: a 2px amber frame inside the card, and a 4px-corner tab on its top edge", () => {
    setup({ state: "waiting", stage: "build", ask: "Wants to run tests" })
    const card = document.querySelector("[data-kanban-card]") as HTMLElement
    expect(card.className).toContain("inset-ring-2")
    expect(card.className).toContain("inset-ring-state-approval")
    expect(card.className).not.toMatch(/(^|\s)ring-2(\s|$)/)
    const tab = document.querySelector("[data-slot=waiting-tab]") as HTMLElement
    expect(tab.className).toContain("rounded-xs")
    expect(tab.className).toContain("-top-2")
    expect(tab.className).toContain("left-2.5")
  })

  it("over the waiting gate: the frame and tab turn red", () => {
    setup({ state: "waiting", stage: "build", ask: "Wants to run tests", waitingOver: true })
    expect((document.querySelector("[data-kanban-card]") as HTMLElement).className).toContain("inset-ring-state-error")
    expect(screen.getByText("Over · waiting on you").className).toContain("bg-state-error")
  })

  it("is 8px round with 9/8 padding and a neutral 8% stroke", () => {
    setup({})
    const card = document.querySelector("[data-kanban-card]") as HTMLElement
    expect(card.className).toContain("rounded-md")
    expect(card.className).toContain("px-[9px]")
    expect(card.className).toContain("py-2")
    expect(card.className).toContain("border-foreground/8")
  })

  it("draws plain chips in the label colour at 5%, with tabular digits", () => {
    setup({ stage: "triage", criteria: [{ id: "c1", text: "x", done: false }] })
    const chip = screen.getByText("1 criteria").closest("[data-chip]") as HTMLElement
    expect(chip.className).toContain("bg-foreground/5")
    expect(chip.className).toContain("tabular-nums")
  })
})
