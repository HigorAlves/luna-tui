import type { Board, FoundRepo, Priority, StageId, Task, TaskType } from "../types"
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

export interface BoardService {
  getBoard(): Promise<Board>
  getTask(id: string): Promise<Task | null>
  moveTask(id: string, stage: StageId): Promise<Task>
  createTask(input: NewTaskInput): Promise<Task>
  findRepos(): Promise<FoundRepo[]>
  /** Answers what an agent waits on you for (state `waiting`). */
  answerAgent(id: string, answer: "allow" | "deny"): Promise<Task>
  /** Opening the evidence packet marks it seen; then Looks right shows. */
  markEvidenceSeen(id: string): Promise<Task>
}

const PREFIX: Record<string, string> = { "luna-notch": "LUNA", pandacode: "PAN", site: "LUNA" }

/**
 * The board, held in memory and seeded from the canvas. Same surface the API client will have, so screens and
 * hooks don't change when the dashboard connects to the machine.
 */
export function createBoardService({ latencyMs = 120 }: { latencyMs?: number } = {}): BoardService {
  const board: Board = structuredClone(MOCK_BOARD)
  const wait = <T>(value: T) => new Promise<T>((resolve) => setTimeout(() => resolve(structuredClone(value)), latencyMs))

  const nextId = (projectId: string | null) => {
    const prefix = (projectId && PREFIX[projectId]) ?? "TASK"
    const max = Math.max(0, ...board.tasks.filter((t) => t.id.startsWith(`${prefix}-`)).map((t) => Number(t.id.split("-")[1])))
    return `${prefix}-${max + 1}`
  }

  const find = (id: string) => {
    const found = board.tasks.find((t) => t.id === id)
    if (!found) throw new Error(`No task ${id}`)
    return found
  }

  return {
    getBoard: () => wait(board),
    getTask: (id) => wait(board.tasks.find((t) => t.id === id) ?? null),
    async moveTask(id, stage) {
      const found = find(id)
      found.stage = stage
      return wait(found)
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
      const found = find(id)
      if (found.state !== "waiting" || !found.ask) throw new Error(`${id} asks nothing`)
      const what = found.ask.replace(/^Wants to /, "")
      found.line = `${answer === "allow" ? "Allowed" : "Denied"}: ${what}`
      found.state = "working"
      found.ask = undefined
      if (found.agent) found.agent = { ...found.agent, label: "Working" }
      return wait(found)
    },
    async markEvidenceSeen(id) {
      const found = find(id)
      if (found.evidence) {
        found.evidence = { ...found.evidence, seen: true }
        const done = found.criteria.filter((c) => c.done).length
        found.line = `${done}/${found.criteria.length} criteria · seen by you: yes`
      }
      return wait(found)
    },
  }
}

/** The app's one instance. */
export const boardService = createBoardService()
