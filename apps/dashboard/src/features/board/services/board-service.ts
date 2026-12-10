import { canApprove, placement } from "../lib/stages"
import type { Board, BoardView, FoundRepo, Priority, StageId, Task, TaskType } from "../types"
import { MOCK_BOARD, MOCK_FOUND_REPOS } from "./mock-data"

export interface NewTaskInput {
  title: string
  projectId: string | null
  labels?: string[]
  priority?: Priority
  type?: TaskType
  estimate?: string
  planned?: string
  due?: string
  description?: string
  criteria?: string[]
  subtasks?: string[]
  /** Create and triage: lands in Triage instead of Intake. */
  triage?: boolean
}

/** What a delete removed, with each task's place, so Undo can put it back. */
export type Removed = { task: Task; index: number }[]

export interface BoardService {
  getBoard(): Promise<Board>
  getTask(id: string): Promise<Task | null>
  /** A move through the one gate (`placement`): refused moves throw with the header's words. */
  moveTask(id: string, stage: StageId): Promise<Task>
  createTask(input: NewTaskInput): Promise<Task>
  findRepos(): Promise<FoundRepo[]>
  /** Answers what an agent waits on you for (state `waiting`). */
  answerAgent(id: string, answer: "allow" | "deny"): Promise<Task>
  approve(id: string): Promise<Task>
  looksRight(id: string): Promise<Task>
  /** Stops an auto-approval counting down. */
  hold(id: string): Promise<Task>
  /** Takes Luna's auto-approval back: the card returns to Triage. */
  undoApprove(id: string): Promise<Task>
  setDone(id: string, done: boolean): Promise<Task>
  setPriority(id: string, priority: Priority): Promise<Task>
  setProject(id: string, projectId: string | null): Promise<Task>
  duplicate(id: string): Promise<Task>
  deleteTasks(ids: string[]): Promise<Removed>
  restoreTasks(removed: Removed): Promise<void>
  saveView(name: string, query: string): Promise<BoardView>
  deleteView(id: string): Promise<void>
}

const PREFIX: Record<string, string> = { "luna-notch": "LUNA", pandacode: "PAN", site: "LUNA" }
const RESERVED_VIEWS = ["Everything", "Agents working", "Due soon", "Waiting on you"]

/**
 * The board, held in memory and seeded from the notch's board. Same surface the API client will have, so screens
 * and hooks don't change when the dashboard connects to the machine.
 */
export function createBoardService({ latencyMs = 120 }: { latencyMs?: number } = {}): BoardService {
  const board: Board = structuredClone(MOCK_BOARD)
  const wait = <T>(value: T) => new Promise<T>((resolve) => setTimeout(() => resolve(structuredClone(value)), latencyMs))

  const find = (id: string) => {
    const found = board.tasks.find((t) => t.id === id)
    if (!found) throw new Error(`No task ${id}`)
    return found
  }
  const projectOf = (t: Task) => board.projects.find((p) => p.id === t.projectId)

  const nextId = (projectId: string | null) => {
    const prefix = (projectId && PREFIX[projectId]) ?? "TASK"
    const max = Math.max(0, ...board.tasks.filter((t) => t.id.startsWith(`${prefix}-`)).map((t) => Number(t.id.split("-")[1])))
    return `${prefix}-${max + 1}`
  }

  const toStage = (t: Task, stage: StageId) => {
    t.stage = stage
    t.updatedAt = "now"
    t.doneAt = stage === "done" ? new Date().toISOString() : undefined
    return t
  }

  const approveTask = (t: Task) => {
    if (!canApprove(t, projectOf(t))) throw new Error(`${t.id} can't be approved`)
    t.approvesAt = undefined
    t.state = "ready"
    t.line = undefined
    return toStage(t, "approved")
  }

  return {
    getBoard: () => wait(board),
    getTask: (id) => wait(board.tasks.find((t) => t.id === id) ?? null),
    async moveTask(id, stage) {
      const t = find(id)
      const p = placement(t, stage, projectOf(t))
      if (!p.ok) throw new Error(p.hint || `${id} is already there`)
      if (p.via === "approve") return wait(approveTask(t))
      return wait(toStage(t, p.to))
    },
    async createTask(input) {
      const t: Task = {
        id: nextId(input.projectId),
        title: input.title,
        stage: input.triage ? "triage" : "intake",
        state: "idle",
        projectId: input.projectId ?? "",
        priority: input.priority ?? "none",
        type: input.type ?? "task",
        labels: input.labels ?? [],
        estimate: input.estimate,
        planned: input.planned,
        due: input.due,
        description: input.description,
        criteria: (input.criteria ?? []).map((text, i) => ({ id: `c${i + 1}`, text, done: false })),
        subtasks: (input.subtasks ?? []).map((text, i) => ({ id: `s${i + 1}`, text, done: false })),
        activity: [],
        runs: [],
        changes: [],
        timeline: [],
        createdAt: "now",
        updatedAt: "now",
      }
      board.tasks.unshift(t)
      return wait(t)
    },
    findRepos: () => wait(MOCK_FOUND_REPOS),
    async answerAgent(id, answer) {
      const t = find(id)
      if (t.state !== "waiting" || !t.ask) throw new Error(`${id} asks nothing`)
      const what = t.ask.replace(/^Wants to /, "")
      t.line = `${answer === "allow" ? "Allowed" : "Denied"}: ${what}`
      t.state = "working"
      t.ask = undefined
      t.waitingOver = undefined
      if (t.agent) t.agent = { ...t.agent, label: "Working" }
      return wait(t)
    },
    approve: async (id) => wait(approveTask(find(id))),
    async looksRight(id) {
      const t = find(id)
      if (t.stage !== "evidence") throw new Error(`${id} isn't in Evidence`)
      t.state = "idle"
      return wait(toStage(t, "ship"))
    },
    async hold(id) {
      const t = find(id)
      t.approvesAt = undefined
      return wait(t)
    },
    async undoApprove(id) {
      const t = find(id)
      if (t.stage !== "approved" || !t.approvedByLuna) throw new Error(`Luna didn't approve ${id}`)
      t.approvedByLuna = undefined
      t.state = "approval"
      return wait(toStage(t, "triage"))
    },
    setDone: async (id, done) => wait(toStage(find(id), done ? "done" : "intake")),
    async setPriority(id, priority) {
      const t = find(id)
      t.priority = priority
      return wait(t)
    },
    async setProject(id, projectId) {
      const t = find(id)
      t.projectId = projectId ?? ""
      return wait(t)
    },
    async duplicate(id) {
      const source = find(id)
      const copy: Task = {
        ...structuredClone(source),
        id: nextId(source.projectId),
        stage: "intake",
        state: "idle",
        agent: undefined,
        ask: undefined,
        line: undefined,
        pr: undefined,
        github: undefined,
        runs: [],
        changes: [],
        activity: [],
        timeline: [],
        createdAt: "now",
        updatedAt: "now",
      }
      board.tasks.splice(board.tasks.indexOf(source) + 1, 0, copy)
      return wait(copy)
    },
    async deleteTasks(ids) {
      const removed: Removed = board.tasks.flatMap((task, index) => (ids.includes(task.id) ? [{ task, index }] : []))
      board.tasks = board.tasks.filter((t) => !ids.includes(t.id))
      return wait(removed)
    },
    async restoreTasks(removed) {
      for (const { task, index } of [...removed].sort((a, b) => a.index - b.index)) board.tasks.splice(index, 0, task)
      return wait(undefined)
    },
    async saveView(name, query) {
      const taken = [...RESERVED_VIEWS, ...board.views.map((v) => v.name)].some((n) => n.toLowerCase() === name.trim().toLowerCase())
      if (taken) throw new Error(`“${name.trim()}” is taken`)
      const view: BoardView = { id: `view-${Date.now()}`, name: name.trim(), icon: "saved", query }
      board.views.push(view)
      return wait(view)
    },
    async deleteView(id) {
      board.views = board.views.filter((v) => v.id !== id)
      return wait(undefined)
    },
  }
}

/** The app's one instance. */
export const boardService = createBoardService()
