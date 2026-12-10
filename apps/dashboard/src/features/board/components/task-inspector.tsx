"use client"

import { Button } from "@hardness/ui/components/button"
import { Kbd } from "@hardness/ui/components/kbd"
import { Sheet, SheetClose, SheetContent, SheetTitle } from "@hardness/ui/components/sheet"
import { Skeleton } from "@hardness/ui/components/skeleton"
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@hardness/ui/components/tabs"
import { Copy, X } from "lucide-react"
import Link from "next/link"
import { useState } from "react"
import { useBoard, useTask } from "../hooks/use-board"
import type { Task } from "../types"
import { ProjectDot } from "./project-dot"
import { TaskActivity } from "./task-activity"
import { TaskChanges } from "./task-changes"
import { TaskChips } from "./task-chips"
import { TaskClocks, TaskFocusRow } from "./task-clocks"
import { TaskComposer, useLocalComments } from "./task-composer"
import { TaskCriteria } from "./task-criteria"
import { TaskDescription } from "./task-description"
import { DetailsGrid } from "./task-properties"
import { TaskRunStrip, canStart, comesLater } from "./task-run-strip"
import { TaskRuns } from "./task-runs"
import { TaskSubtasks } from "./task-subtasks"
import { TaskTitle } from "./task-title"
import { TaskWaitBand } from "./task-wait-band"

const taskHref = (id: string) => `/dashboard/board/tasks/${id}`

function Count({ n }: { n: number }) {
  return n > 0 ? <span className="rounded-full bg-muted px-1.5 text-xs font-semibold text-muted-foreground">{n}</span> : null
}

function Header({ task, id }: { task?: Task; id: string }) {
  const { data: board } = useBoard()
  const project = board?.projects.find((p) => p.id === task?.projectId)
  return (
    <div className="flex items-center gap-2 text-xs text-muted-foreground">
      <span className="font-mono text-[11.5px] font-semibold text-foreground">{id}</span>
      {project && (
        <span className="flex items-center gap-1">
          <ProjectDot color={project.color} />
          {project.name}
        </span>
      )}
      <span className="flex-1" />
      <Button size="xs" variant="ghost" className="text-link" title="The ticket's full page (⌘↩)" render={<Link href={taskHref(id)} />}>
        Open full page <Kbd aria-hidden="true">⌘↩</Kbd>
      </Button>
      {task && (
        <Button
          size="icon-xs"
          variant="ghost"
          type="button"
          aria-label="Save as template"
          title="Save as template: a new task like this one, any time"
          onClick={comesLater("Saving a template")}
        >
          <Copy aria-hidden="true" />
        </Button>
      )}
      <SheetClose render={<Button size="icon-xs" variant="ghost" type="button" aria-label="Close the card (esc)" title="Close the card (esc)" />}>
        <X aria-hidden="true" />
      </SheetClose>
    </div>
  )
}

function Message({ id, title, text }: { id: string; title: string; text?: string }) {
  return (
    <div className="flex flex-col gap-3 p-4">
      <Header id={id} />
      <SheetTitle className="text-base font-semibold">{title}</SheetTitle>
      {text && <p className="text-sm text-muted-foreground">{text}</p>}
    </div>
  )
}

function Loaded({ task }: { task: Task }) {
  const { data: board } = useBoard()
  const { posted, post } = useLocalComments()
  // While an agent waits on you, the answer is the news: open on Activity.
  const [tab, setTab] = useState(task.state === "waiting" ? "activity" : "details")
  const project = board?.projects.find((p) => p.id === task.projectId)
  const stageCount = board?.tasks.filter((t) => t.stage === task.stage).length
  const activity = [...posted, ...task.activity]

  return (
    <>
      <div className="flex max-h-[60%] shrink-0 flex-col gap-2.5 overflow-y-auto border-b p-4 pb-3">
        <Header task={task} id={task.id} />
        <SheetTitle className="text-base font-bold leading-snug">
          <TaskTitle title={task.title} />
        </SheetTitle>
        <TaskChips task={task} project={project} />
        <TaskRunStrip task={task} />
        <TaskWaitBand task={task} />
      </div>
      <Tabs value={tab} onValueChange={(v) => v && setTab(v)} className="min-h-0 flex-1 gap-0">
        <TabsList variant="line" className="w-full justify-start gap-4 border-b px-4">
          <TabsTrigger value="details" className="flex-none">
            Details
          </TabsTrigger>
          <TabsTrigger value="activity" className="flex-none">
            Activity <Count n={activity.length} />
          </TabsTrigger>
          <TabsTrigger value="runs" className="flex-none">
            Runs <Count n={task.runs.length} />
          </TabsTrigger>
          <TabsTrigger value="changes" className="flex-none">
            Changes <Count n={task.changes.length} />
          </TabsTrigger>
        </TabsList>
        <div className="min-h-0 flex-1 overflow-y-auto">
          <TabsContent value="details" className="flex flex-col gap-4 p-3">
            <DetailsGrid task={task} project={project} stageCount={stageCount} />
            <div className="flex flex-col gap-4 px-2">
              <TaskClocks task={task} />
              <TaskFocusRow task={task} />
              <TaskCriteria criteria={task.criteria} description={task.description} />
              <TaskSubtasks subtasks={task.subtasks} />
              <TaskDescription text={task.description} clamp />
            </div>
          </TabsContent>
          <TabsContent value="activity" className="p-4">
            <TaskActivity items={activity} />
          </TabsContent>
          <TabsContent value="runs" className="p-4">
            <TaskRuns runs={task.runs} onStartAnother={canStart(task, project) ? comesLater("Starting a run") : undefined} />
          </TabsContent>
          <TabsContent value="changes" className="p-4">
            <TaskChanges changes={task.changes} />
          </TabsContent>
        </div>
      </Tabs>
      <div className="border-t px-4 py-2.5">
        <TaskComposer onPost={post} />
      </div>
    </>
  )
}

function Body({ taskId }: { taskId: string }) {
  const { data: task, isPending } = useTask(taskId)
  if (isPending) {
    return (
      <div role="status" aria-label="Loading task" className="flex flex-col gap-3 p-4">
        <SheetTitle className="sr-only">Loading task</SheetTitle>
        <Skeleton className="h-4 w-24" />
        <Skeleton className="h-6 w-3/4" />
        <Skeleton className="h-6 w-1/2" />
        <Skeleton className="h-16 w-full" />
      </div>
    )
  }
  if (!task) return <Message id={taskId} title="Task not found" text={`There is no task ${taskId} on the board.`} />
  return <Loaded key={task.id} task={task} />
}

/** The right-side panel beside the board (Esc and the close button leave it). Details, Activity, Runs and Changes. */
export function TaskInspector({ taskId, onClose }: { taskId: string | null; onClose: () => void }) {
  return (
    <Sheet open={Boolean(taskId)} onOpenChange={(open) => !open && onClose()} modal={false}>
      <SheetContent
        side="right"
        showCloseButton={false}
        showOverlay={false}
        className="w-full gap-0 bg-background data-[side=right]:w-full data-[side=right]:sm:max-w-[480px]"
      >
        {taskId && <Body taskId={taskId} />}
      </SheetContent>
    </Sheet>
  )
}
