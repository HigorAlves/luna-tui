"use client"

import { Button } from "@hardness/ui/components/button"
import { Skeleton } from "@hardness/ui/components/skeleton"
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@hardness/ui/components/tabs"
import { ArrowLeft, ChevronDown, ChevronUp, Link2 } from "lucide-react"
import Link from "next/link"
import { useBoard, useTask } from "../hooks/use-board"
import type { Task } from "../types"
import { ProjectDot } from "./project-dot"
import { TaskActivity } from "./task-activity"
import { TaskAgentCard } from "./task-agent-card"
import { TaskChanges } from "./task-changes"
import { TaskChips } from "./task-chips"
import { TaskComposer, useLocalComments } from "./task-composer"
import { TaskCriteria } from "./task-criteria"
import { TaskPropertiesRail } from "./task-properties"
import { TaskRuns } from "./task-runs"
import { TaskStageStrip } from "./task-stage-strip"
import { TaskSubtasks } from "./task-subtasks"
import { TaskTimelinePanel } from "./task-timeline"

const BOARD = "/dashboard/board"
const taskHref = (id: string) => `${BOARD}/tasks/${id}`

function Count({ n }: { n: number }) {
  return n > 0 ? <span className="rounded-full bg-muted px-1.5 text-xs font-semibold text-muted-foreground">{n}</span> : null
}

function NavButton({ href, label, children }: { href?: string; label: string; children: React.ReactNode }) {
  return href ? (
    <Button size="icon-xs" variant="ghost" aria-label={label} render={<Link href={href} />}>
      {children}
    </Button>
  ) : (
    <Button size="icon-xs" variant="ghost" aria-label={label} disabled type="button">
      {children}
    </Button>
  )
}

function Header({ id, task, prev, next, position }: { id: string; task?: Task; prev?: string; next?: string; position?: string }) {
  const { data: board } = useBoard()
  const project = board?.projects.find((p) => p.id === task?.projectId)
  return (
    <header className="flex h-13 shrink-0 flex-wrap items-center gap-2 border-b px-4 text-sm">
      <Button size="icon-xs" variant="ghost" aria-label="Back to the board" render={<Link href={BOARD} />}>
        <ArrowLeft aria-hidden="true" />
      </Button>
      <nav aria-label="Breadcrumb" className="flex items-center gap-2 text-muted-foreground">
        <Link href={BOARD} className="hover:text-foreground">Board</Link>
        {project && (
          <>
            <span aria-hidden="true">/</span>
            <span className="flex items-center gap-1.5"><ProjectDot color={project.color} />{project.name}</span>
          </>
        )}
        <span aria-hidden="true">/</span>
        <span aria-current="page" className="font-mono text-xs font-semibold text-foreground">{id}</span>
      </nav>
      <span className="flex-1" />
      {position && <span className="text-xs text-muted-foreground">{position}</span>}
      <NavButton label="Previous task" href={prev && taskHref(prev)}><ChevronUp aria-hidden="true" /></NavButton>
      <NavButton label="Next task" href={next && taskHref(next)}><ChevronDown aria-hidden="true" /></NavButton>
      <Button
        size="icon-xs"
        variant="ghost"
        aria-label="Copy link"
        type="button"
        onClick={() => void navigator.clipboard?.writeText(window.location.href)}
      >
        <Link2 aria-hidden="true" />
      </Button>
    </header>
  )
}

function Content({ task }: { task: Task }) {
  const { data: board } = useBoard()
  const { posted, post } = useLocalComments()
  const project = board?.projects.find((p) => p.id === task.projectId)
  const stageCount = board?.tasks.filter((t) => t.stage === task.stage).length
  const activity = [...posted, ...task.activity]
  const comments = activity.filter((a) => a.kind === "comment")

  return (
    <div className="flex min-h-0 flex-1 flex-col lg:flex-row">
      <section className="flex min-w-0 flex-1 flex-col gap-4 px-4 py-5 sm:px-6 lg:overflow-y-auto lg:px-10">
        <div className="flex flex-col gap-2.5">
          <h1 className="text-xl font-bold leading-tight">{task.title}</h1>
          <TaskChips task={task} project={project} full />
        </div>
        <TaskStageStrip task={task} />
        <TaskAgentCard task={task} variant="full" />
        <section className="flex flex-col gap-1">
          <h2 className="text-xs font-semibold">Description</h2>
          {task.description ? <p className="text-sm text-muted-foreground">{task.description}</p> : <p className="text-xs text-muted-foreground">No description yet</p>}
        </section>
        <TaskCriteria criteria={task.criteria} suggest />
        <TaskSubtasks subtasks={task.subtasks} allowAdd />
        <Tabs defaultValue="activity" className="gap-3">
          <TabsList variant="line" className="w-full justify-start gap-4 border-b">
            <TabsTrigger value="activity" className="flex-none">Activity</TabsTrigger>
            <TabsTrigger value="comments" className="flex-none">Comments <Count n={comments.length} /></TabsTrigger>
            <TabsTrigger value="runs" className="flex-none">Runs <Count n={task.runs.length} /></TabsTrigger>
            <TabsTrigger value="changes" className="flex-none">Changes <Count n={task.changes.length} /></TabsTrigger>
            <TabsTrigger value="timeline" className="flex-none">Timeline</TabsTrigger>
          </TabsList>
          <TabsContent value="activity"><TaskActivity items={activity} /></TabsContent>
          <TabsContent value="comments"><TaskActivity items={activity} only="comment" /></TabsContent>
          <TabsContent value="runs"><TaskRuns runs={task.runs} /></TabsContent>
          <TabsContent value="changes"><TaskChanges changes={task.changes} /></TabsContent>
          <TabsContent value="timeline"><TaskTimelinePanel task={task} defaultMode="everything" /></TabsContent>
        </Tabs>
        <TaskComposer onPost={post} />
      </section>
      <aside className="shrink-0 border-t px-5 py-4 lg:w-80 lg:overflow-y-auto lg:border-l lg:border-t-0">
        <TaskPropertiesRail task={task} project={project} stageCount={stageCount} />
      </aside>
    </div>
  )
}

/** The full task page: breadcrumb, previous/next through the open tasks, content, and the Properties column. */
export function TaskDetailScreen({ taskId }: { taskId: string }) {
  const { data: task, isPending } = useTask(taskId)
  const { data: board } = useBoard()
  const open = board?.tasks.filter((t) => t.stage !== "done") ?? []
  const idx = open.findIndex((t) => t.id === taskId)
  const nav = idx === -1 ? {} : { prev: open[idx - 1]?.id, next: open[idx + 1]?.id, position: `${idx + 1} of ${open.length}` }

  return (
    <div className="flex h-full min-h-0 flex-col bg-background">
      <Header id={taskId} task={task ?? undefined} {...nav} />
      {isPending ? (
        <div role="status" aria-label="Loading task" className="flex flex-col gap-3 p-6">
          <Skeleton className="h-7 w-1/2" />
          <Skeleton className="h-6 w-1/3" />
          <Skeleton className="h-24 w-full" />
        </div>
      ) : task ? (
        <Content key={task.id} task={task} />
      ) : (
        <div className="flex flex-col gap-1 p-6">
          <h1 className="text-base font-semibold">Task not found</h1>
          <p className="text-sm text-muted-foreground">There is no task {taskId} on the board.</p>
        </div>
      )}
    </div>
  )
}
