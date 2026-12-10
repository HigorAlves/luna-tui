import { cn } from "@hardness/ui/lib/utils"
import type { ReactNode } from "react"
import { STAGE_BY_ID } from "../lib/stages"
import type { Project, Task } from "../types"
import { PRIORITY_LABEL, PriorityIcon } from "./priority-icon"
import { ProjectDot } from "./project-dot"
import { usd } from "./task-agent-card"
import { Tag } from "./task-chips"

export interface Property {
  label: string
  value: ReactNode
}

const TYPE_LABEL = { bug: "Bug", feature: "Feature", task: "Task", chore: "Chore" } as const

const muted = (text: string) => <span className="text-muted-foreground">{text}</span>

const stageValue = (task: Task, stageCount?: number) => {
  const stage = STAGE_BY_ID[task.stage]
  return stage.limit && stageCount !== undefined ? `${stage.name} · ${stageCount} / ${stage.limit}` : stage.name
}

const priority = (task: Task) => (
  <span className="flex items-center gap-1.5">
    <PriorityIcon priority={task.priority} />
    {PRIORITY_LABEL[task.priority]}
  </span>
)

const estimate = (task: Task) => (task.estimate ? [task.estimate, task.spent && `${task.spent} spent`].filter(Boolean).join(" · ") : undefined)

const jira = (task: Task) =>
  task.jira && (
    <span className="flex items-center gap-1.5">
      <span className="font-mono text-xs">{task.jira.key}</span>
      <span className="rounded-xs bg-state-working/15 px-1.5 py-0.5 text-[10px] font-bold uppercase text-state-working-text">{task.jira.status}</span>
    </span>
  )

const keep = (items: (Property | false | undefined | null | "")[]): Property[] => items.filter(Boolean) as Property[]

/** The inspector's 2-column grid: what is set, nothing else. */
export function inspectorProperties(task: Task, stageCount?: number): Property[] {
  return keep([
    { label: "Priority", value: priority(task) },
    { label: "Stage", value: stageValue(task, stageCount) },
    { label: "Type", value: TYPE_LABEL[task.type] },
    task.labels.length > 0 && { label: "Labels", value: <span className="flex flex-wrap gap-1">{task.labels.map((l) => <Tag key={l}>{l}</Tag>)}</span> },
    estimate(task) && { label: "Estimate", value: estimate(task) },
    task.planned && { label: "Planned", value: task.planned },
    task.runsOn && { label: "Runs on", value: task.runsOn },
    task.branch && { label: "Branch", value: <span className="font-mono text-xs">{task.branch}</span> },
    task.pr && { label: "Pull request", value: `#${task.pr.number} · ${task.pr.status}` },
    task.jira && { label: "Jira", value: jira(task) },
  ])
}

/** The full page's Properties rail, in its groups. */
export function railProperties(task: Task, project: Project | undefined, stageCount?: number): { title: string; items: Property[] }[] {
  const groups = [
    {
      title: "Properties",
      items: keep([
        { label: "Stage", value: stageValue(task, stageCount) },
        { label: "Priority", value: priority(task) },
        {
          label: "Project",
          value: (
            <span className="flex items-center gap-1.5">
              {project && <ProjectDot color={project.color} />}
              {project?.name ?? task.projectId}
            </span>
          ),
        },
        { label: "Type", value: TYPE_LABEL[task.type] },
        task.labels.length > 0 && { label: "Labels", value: <span className="flex flex-wrap gap-1">{task.labels.map((l) => <Tag key={l}>{l}</Tag>)}</span> },
        estimate(task) && { label: "Estimate", value: estimate(task) },
        task.due && { label: "Due", value: <span className={cn(task.dueSoon && "text-state-error-text")}>{task.due}</span> },
        task.planned && { label: "Planned", value: task.planned },
      ]),
    },
    {
      title: "Agent",
      items: keep([
        task.harness && { label: "Harness", value: task.harness },
        task.runsOn && { label: "Runs on", value: task.runsOn },
        task.agent && { label: "Spent", value: `${usd(task.agent.spentUsd)} of ${usd(task.agent.budgetUsd)}` },
      ]),
    },
    {
      title: "Links",
      items: keep([
        task.branch && { label: "Branch", value: <span className="font-mono text-xs">{task.branch}</span> },
        task.pr
          ? { label: "Pull request", value: `#${task.pr.number} · ${task.pr.status}` }
          : task.stage === "build" && { label: "Pull request", value: muted("Opens at the end of Build") },
        task.jira && { label: "Jira", value: jira(task) },
      ]),
    },
    { title: "Clocks", items: (task.clocks ?? []).map((c) => ({ label: c.label, value: <span className={cn(c.over && "text-state-error-text")}>{c.value}</span> })) },
  ]
  return groups.filter((g) => g.items.length > 0)
}

export function PropertyList({ items, columns = 1, className }: { items: Property[]; columns?: 1 | 2; className?: string }) {
  return (
    <dl className={cn("grid gap-x-3 gap-y-0.5", columns === 2 ? "grid-cols-2" : "grid-cols-1", className)}>
      {items.map((p) => (
        <div key={p.label} className="flex min-w-0 flex-col rounded-sm px-2 py-1.5">
          <dt className="text-xs text-muted-foreground">{p.label}</dt>
          <dd className="min-w-0 text-sm">{p.value}</dd>
        </div>
      ))}
    </dl>
  )
}

/** The full page's right column. */
export function TaskPropertiesRail({ task, project, stageCount }: { task: Task; project?: Project; stageCount?: number }) {
  return (
    <div className="flex flex-col gap-4">
      {railProperties(task, project, stageCount).map((g, i) => (
        <section key={g.title} aria-label={g.title} className={cn(i > 0 && "border-t pt-4")}>
          <h2 className="px-2 text-xs font-semibold text-muted-foreground">{g.title}</h2>
          <PropertyList items={g.items} />
        </section>
      ))}
      <p className="px-2 text-xs text-muted-foreground">
        Created {task.createdAt} · updated {task.updatedAt}
      </p>
    </div>
  )
}
