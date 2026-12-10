"use client"

import { Button } from "@hardness/ui/components/button"
import { Kbd } from "@hardness/ui/components/kbd"
import { Switch } from "@hardness/ui/components/switch"
import { Textarea } from "@hardness/ui/components/textarea"
import { Tooltip, TooltipContent, TooltipTrigger } from "@hardness/ui/components/tooltip"
import { toast } from "@hardness/ui/components/sonner"
import { type KeyboardEvent, useState } from "react"
import { useBoard, useCreateTask } from "../hooks/use-board"
import { parseQuickCapture } from "../lib/quick-capture"
import type { NewTaskInput } from "../services/board-service"
import type { Priority, Project, TaskType } from "../types"
import { ChipPicker } from "./chip-picker"
import { DayChip, EstimateChip, LabelsChips, PriorityChip, ProjectChip, TypeChip, formatEstimate } from "./new-task-chips"
import { NewTaskListField } from "./new-task-list-field"
import { NewTaskTitle } from "./new-task-title"

export interface NewTaskKept {
  projectId: string | null
  priority: Priority
}

/** What the chips hold when you picked them yourself; a token typed later takes the field back. */
interface Picked {
  projectId?: string | null
  priority?: Priority
  type?: TaskType
  estimate?: string | null
  planned?: string | null
  due?: string | null
}

const slug = (s: string) => s.toLowerCase().replace(/[^\w.-]+/g, "-")
const findProject = (projects: Project[], token?: string) =>
  token ? projects.find((p) => p.id === token || slug(p.name) === token.toLowerCase()) : undefined

/** The sheet's body and footer. The shell remounts it (a new `key`) for each new task, so state starts fresh. */
export function NewTaskForm({
  initial,
  createMore,
  onCreateMoreChange,
  onCancel,
  onCreated,
}: {
  initial: NewTaskKept
  createMore: boolean
  onCreateMoreChange: (v: boolean) => void
  onCancel: () => void
  onCreated: (kept: NewTaskKept) => void
}) {
  const { data: board } = useBoard()
  const create = useCreateTask()
  const projects = board?.projects ?? []
  const templates = board?.templates ?? []

  const [title, setTitle] = useState("")
  const [picked, setPicked] = useState<Picked>({ projectId: initial.projectId, priority: initial.priority })
  const [labels, setLabels] = useState<string[]>([])
  const [description, setDescription] = useState("")
  const [criteria, setCriteria] = useState<string[]>([])
  const [subtasks, setSubtasks] = useState<string[]>([])
  const [busy, setBusy] = useState(false)

  const parsed = parseQuickCapture(title)
  const tokenProject = findProject(projects, parsed.project)
  const projectId = (tokenProject ? tokenProject.id : picked.projectId) ?? null
  const project = projects.find((p) => p.id === projectId)
  const priority: Priority = parsed.priority ?? picked.priority ?? "none"
  const type: TaskType = picked.type ?? "task"
  const estimate = parsed.estimateMinutes ? formatEstimate(parsed.estimateMinutes) : (picked.estimate ?? null)
  const planned = parsed.planned ?? picked.planned ?? null
  const due = picked.due ?? null
  const allLabels = [...new Set([...labels, ...parsed.labels])]

  const hasFolder = Boolean(project?.folder)
  const canCreate = parsed.title.trim() !== "" && !busy

  // A token wins while it is in the title; the chip is yours again once you pick it by hand.
  const pick = (p: Picked) => setPicked((prev) => ({ ...prev, ...p }))
  const pickTokenField = (p: Picked, tokenSet: boolean) => {
    if (tokenSet) setTitle((t) => stripToken(t, p))
    pick(p)
  }

  const submit = async (triage: boolean) => {
    if (!canCreate) return
    setBusy(true)
    const input: NewTaskInput = {
      title: parsed.title.trim(),
      projectId,
      labels: allLabels,
      priority,
      type,
      estimate: estimate ?? undefined,
      planned: planned ?? undefined,
      due: due ?? undefined,
      description: description.trim() || undefined,
      criteria: criteria.map((c) => c.trim()).filter(Boolean),
      subtasks: subtasks.map((s) => s.trim()).filter(Boolean),
      triage: triage && hasFolder,
    }
    try {
      const task = await create.mutateAsync(input)
      toast.success(`Created ${task?.id ?? "task"}`, { description: input.triage ? "Sent to Triage" : "Lands in Intake" })
      onCreated({ projectId, priority })
    } catch (e) {
      toast.error("Could not create the task", { description: e instanceof Error ? e.message : undefined })
      setBusy(false)
    }
  }

  const onKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) {
      e.preventDefault()
      void submit(e.shiftKey)
    }
  }

  const applyTemplate = (id: string) => {
    const t = templates.find((x) => x.id === id)
    if (!t) return
    setTitle((cur) => (cur.trim() ? cur : t.name))
    pick({ estimate: t.estimate })
  }

  return (
    // biome-ignore lint/a11y/noStaticElementInteractions: catches the sheet's ⌘↩ / ⌘⇧↩ from any field inside
    <div onKeyDown={onKeyDown} className="flex min-h-0 flex-1 flex-col">
      <div className="flex flex-col gap-4 overflow-y-auto px-5 pt-4 pb-5">
        <div className="flex items-center gap-2 text-xs text-muted-foreground">
          <nav aria-label="Breadcrumb" className="flex items-center gap-1.5">
            <span>{project?.name ?? "No project"}</span>
            <span aria-hidden="true">/</span>
            <span className="text-foreground">New task</span>
          </nav>
          <span className="rounded-sm bg-muted px-1.5 py-0.5">Lands in Intake</span>
          <span className="flex-1" />
          {templates.length > 0 && (
            <ChipPicker
              label="Template"
              ariaLabel="From a template"
              valueLabel="From a template"
              value={null}
              options={templates.map((t) => ({ value: t.id, label: t.name }))}
              onChange={applyTemplate}
            />
          )}
        </div>

        <div className="flex flex-col gap-1">
          <NewTaskTitle value={title} onChange={(v) => setTitle(v)} autoFocus />
          <p className="text-xs text-muted-foreground">
            Quick capture works here: <code>#label @project =45m !1 tomorrow</code>. Each token becomes its chip below.
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-1.5">
          <PriorityChip value={priority} onChange={(v) => pickTokenField({ priority: v }, parsed.priority !== undefined)} />
          <ProjectChip projects={projects} value={projectId} onChange={(v) => pickTokenField({ projectId: v }, Boolean(tokenProject))} />
          <TypeChip value={type} onChange={(v) => pick({ type: v })} />
          <EstimateChip value={estimate} onChange={(v) => pickTokenField({ estimate: v }, parsed.estimateMinutes !== undefined)} />
          <DayChip label="Planned" empty="Not planned" value={planned} onChange={(v) => pickTokenField({ planned: v }, parsed.planned !== undefined)} />
          <DayChip label="Due" empty="No due date" value={due} onChange={(v) => pick({ due: v })} />
          <LabelsChips value={allLabels} onChange={(v) => setLabels(v.filter((l) => !parsed.labels.includes(l)) )} />
        </div>

        <section aria-label="Description" className="flex flex-col gap-1.5">
          <div className="flex items-baseline gap-2">
            <h3 className="text-sm font-medium">Description</h3>
            <span className="text-xs text-muted-foreground">Markdown · the agent's brief</span>
          </div>
          <Textarea
            aria-label="Description"
            value={description}
            onChange={(e) => setDescription(e.target.value)}
            placeholder="What is wrong, or what should exist, and why."
            className="min-h-24"
          />
        </section>

        <NewTaskListField
          heading="Acceptance criteria"
          itemLabel="Criterion"
          addLabel="Add a criterion"
          items={criteria}
          onChange={setCriteria}
          action={
            <Tooltip>
              <TooltipTrigger render={<span tabIndex={0} />} className="rounded-sm outline-none focus-visible:ring-2 focus-visible:ring-ring/50">
                <Button variant="ghost" size="sm" disabled>
                  Write them from the description
                </Button>
              </TooltipTrigger>
              <TooltipContent>Coming later</TooltipContent>
            </Tooltip>
          }
        />
        <NewTaskListField heading="Subtasks" itemLabel="Subtask" addLabel="Add a subtask" items={subtasks} onChange={setSubtasks} />

        {project && (
          <div className="flex items-center gap-2 rounded-lg border bg-card px-3 py-2 text-sm">
            {hasFolder ? (
              <span>
                Claude Code <Dot /> Opus 5.5 <Dot /> High <Dot /> Edits allowed <Dot />{" "}
                <span className="text-muted-foreground">The project's harness</span>
              </span>
            ) : (
              <span className="text-muted-foreground">Pick its folder to run an agent</span>
            )}
          </div>
        )}
      </div>

      <div className="flex items-center gap-3 border-t bg-muted/50 px-5 py-3">
        <label className="flex items-center gap-2 text-sm">
          <Switch size="sm" aria-label="Create more" checked={createMore} onCheckedChange={(v) => onCreateMoreChange(Boolean(v))} />
          Create more
        </label>
        <span className="flex-1" />
        <Button variant="ghost" onClick={onCancel}>
          Cancel <Kbd aria-hidden="true">esc</Kbd>
        </Button>
        {hasFolder && (
          <Button variant="outline" disabled={!canCreate} aria-keyshortcuts="Meta+Shift+Enter" onClick={() => submit(true)}>
            Create and triage <Kbd aria-hidden="true">⌘⇧↩</Kbd>
          </Button>
        )}
        <Button disabled={!canCreate} aria-keyshortcuts="Meta+Enter" onClick={() => submit(false)}>
          Create <Kbd aria-hidden="true">⌘↩</Kbd>
        </Button>
      </div>
    </div>
  )
}

const Dot = () => (
  <span aria-hidden="true" className="px-1 text-muted-foreground">
    ·
  </span>
)

/** Picking a chip by hand while its token is still in the title removes the token, so the pick shows. */
function stripToken(title: string, p: Picked) {
  const drop = (re: RegExp) =>
    title
      .split(/(\s+)/)
      .filter((w) => !re.test(w))
      .join("")
  if (p.priority !== undefined) return drop(/^!([0-4])$/)
  if (p.projectId !== undefined) return drop(/^@[\w.-]+$/)
  if (p.estimate !== undefined) return drop(/^=\d+(m|h)$/)
  if (p.planned !== undefined) return drop(/^(today|tomorrow)$/i)
  return title
}
