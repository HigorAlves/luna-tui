"use client"

import { cn } from "@hardness/ui/lib/utils"
import type { ReactNode } from "react"
import { STAGE_BY_ID } from "../lib/stages"
import type { Project, Task } from "../types"
import { PRIORITY_LABEL, PriorityIcon } from "./priority-icon"
import { ProjectDot } from "./project-dot"
import { StageIcon } from "./stage-icon"
import { TYPE_LABEL, Tag } from "./task-chips"
import { PriorityPicker, ProjectPicker, StagePicker, triggerClass } from "./task-pickers"
import { usd } from "./task-run-strip"

const none = <span className="text-muted-foreground">None</span>

/** "Build · 2 / 3" with a limit, else "Build". */
export function stageLine(task: Task, stageCount?: number): string {
  const stage = STAGE_BY_ID[task.stage]
  return stage.limit && stageCount !== undefined ? `${stage.name} · ${stageCount} / ${stage.limit}` : stage.name
}

/** "3h · 1h 10m spent". */
export function estimateLine(task: Task): string | undefined {
  return task.estimate ? [task.estimate, task.spent && `${task.spent} spent`].filter(Boolean).join(" · ") : undefined
}

const labels = (task: Task) =>
  task.labels.length > 0 ? (
    <span className="flex flex-wrap gap-1">
      {task.labels.map((l) => (
        <Tag key={l}>{l}</Tag>
      ))}
    </span>
  ) : (
    none
  )

const projectValue = (project: Project | undefined) =>
  project ? (
    <span className="flex items-center gap-1.5">
      <ProjectDot color={project.color} />
      {project.name}
    </span>
  ) : (
    none
  )

const stageValue = (task: Task, stageCount?: number) => (
  <span className="flex items-center gap-1.5">
    <StageIcon stage={task.stage} />
    {stageLine(task, stageCount)}
  </span>
)

const priorityValue = (task: Task) => (
  <span className="flex items-center gap-1.5">
    <PriorityIcon priority={task.priority} />
    {PRIORITY_LABEL[task.priority]}
  </span>
)

interface Props {
  task: Task
  project?: Project
  stageCount?: number
}

function Cell({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="flex min-w-0 flex-col rounded-sm px-2 py-1.5">
      <dt className="text-xs text-muted-foreground">{label}</dt>
      <dd className="min-w-0 text-sm">{children}</dd>
    </div>
  )
}

const cellButton = triggerClass("-mx-1 w-[calc(100%+0.5rem)] min-w-0 rounded-sm px-1 text-start hover:bg-accent")

/** The inspector's grid: two columns of cells; Priority, Stage and Project open their pickers. */
export function DetailsGrid({ task, project, stageCount }: Props) {
  return (
    <dl aria-label="Task fields" className="grid grid-cols-2 gap-x-3 gap-y-0.5">
      <Cell label="Priority">
        <PriorityPicker task={task} label={`Priority: ${PRIORITY_LABEL[task.priority]}`} className={cellButton}>
          {priorityValue(task)}
        </PriorityPicker>
      </Cell>
      <Cell label="Stage">
        <StagePicker task={task} label={`Stage: ${STAGE_BY_ID[task.stage].name}`} className={cellButton}>
          {stageValue(task, stageCount)}
        </StagePicker>
      </Cell>
      <Cell label="Type">{TYPE_LABEL[task.type]}</Cell>
      <Cell label="Labels">{labels(task)}</Cell>
      <Cell label="Estimate">{estimateLine(task) ?? none}</Cell>
      <Cell label="Planned">{task.planned ?? <span className="text-muted-foreground">Not planned</span>}</Cell>
      {task.projectId && <Cell label="Runs on">{task.runsOn ?? task.engine ?? none}</Cell>}
      <Cell label="Project">
        <ProjectPicker task={task} label={`Project: ${project?.name ?? "none"}`} className={cellButton}>
          {projectValue(project)}
        </ProjectPicker>
      </Cell>
      <Cell label="Due">{task.due ? <span className={cn(task.dueSoon && "text-state-error-text")}>{task.due}</span> : none}</Cell>
      <Cell label="Repeat">{task.repeat ?? "Does not repeat"}</Cell>
      {task.pr && <Cell label="Pull request">{`#${task.pr.number} · ${task.pr.status}`}</Cell>}
    </dl>
  )
}

function RailRow({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="flex h-[30px] items-center gap-2 text-sm">
      <dt className="w-[92px] shrink-0 text-xs text-muted-foreground">{label}</dt>
      <dd className="flex min-w-0 flex-1 items-center truncate">{children}</dd>
    </div>
  )
}

const railButton = triggerClass("flex h-7 min-w-0 flex-1 items-center rounded-sm px-1 text-start text-sm hover:bg-accent")

function RailGroup({ title, first, children }: { title: string; first?: boolean; children: ReactNode }) {
  return (
    <section aria-label={title} className={cn(!first && "border-t pt-3")}>
      <h2 className="mb-1 text-xs font-semibold text-muted-foreground">{title}</h2>
      <dl>{children}</dl>
    </section>
  )
}

/** The full page's right column: Properties, Agent, Links, Clocks, then when it was created and updated. */
export function TaskPropertiesRail({ task, project, stageCount }: Props) {
  const clocks = task.clocks ?? []
  const engine = task.engine
  const showAgent = task.harness || engine || task.runsOn || task.agent
  const prSoon = !task.pr && (task.stage === "build" || task.stage === "approved")
  const showLinks = task.branch || task.pr || prSoon
  return (
    <div className="flex flex-col gap-3">
      <RailGroup title="Properties" first>
        <RailRow label="Stage">
          <StagePicker task={task} label={`Stage: ${STAGE_BY_ID[task.stage].name}`} className={railButton}>
            {stageValue(task, stageCount)}
          </StagePicker>
        </RailRow>
        <RailRow label="Priority">
          <PriorityPicker task={task} label={`Priority: ${PRIORITY_LABEL[task.priority]}`} className={railButton}>
            {priorityValue(task)}
          </PriorityPicker>
        </RailRow>
        <RailRow label="Project">
          <ProjectPicker task={task} label={`Project: ${project?.name ?? "none"}`} className={railButton}>
            {projectValue(project)}
          </ProjectPicker>
        </RailRow>
        <RailRow label="Type">{TYPE_LABEL[task.type]}</RailRow>
        <RailRow label="Labels">{labels(task)}</RailRow>
        <RailRow label="Estimate">{estimateLine(task) ?? none}</RailRow>
        <RailRow label="Due">{task.due ? <span className={cn(task.dueSoon && "text-state-error-text")}>{task.due}</span> : none}</RailRow>
        <RailRow label="Planned">{task.planned ?? <span className="text-muted-foreground">Not planned</span>}</RailRow>
      </RailGroup>
      {showAgent && (
        <RailGroup title="Agent">
          {task.harness && <RailRow label="Harness">{task.harness}</RailRow>}
          {engine && <RailRow label="Engine">{engine}</RailRow>}
          {task.runsOn && <RailRow label="Runs on">{task.runsOn}</RailRow>}
          {task.agent && <RailRow label="Spent">{`${usd(task.agent.spentUsd)} of ${usd(task.agent.budgetUsd)}`}</RailRow>}
        </RailGroup>
      )}
      {showLinks && (
        <RailGroup title="Links">
          {task.branch && (
            <RailRow label="Branch">
              <span className="truncate font-mono text-xs">{task.branch}</span>
            </RailRow>
          )}
          {(task.pr || prSoon) && (
            <RailRow label="Pull request">
              {task.pr ? `#${task.pr.number} · ${task.pr.status}` : <span className="text-muted-foreground">Opens at the end of Build</span>}
            </RailRow>
          )}
        </RailGroup>
      )}
      {clocks.length > 0 && (
        <RailGroup title="Clocks">
          {clocks.map((c) => (
            <RailRow key={c.label} label={c.label}>
              <span className={cn("tabular-nums", c.over && "text-state-error-text")}>{c.value}</span>
            </RailRow>
          ))}
        </RailGroup>
      )}
      <p className="text-xs text-muted-foreground">
        Created {task.createdAt} · updated {task.updatedAt}
      </p>
    </div>
  )
}
