"use client"

import { Button } from "@hardness/ui/components/button"
import { Sheet, SheetClose, SheetContent, SheetTitle } from "@hardness/ui/components/sheet"
import { Skeleton } from "@hardness/ui/components/skeleton"
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@hardness/ui/components/tabs"
import { Maximize2, X } from "lucide-react"
import Link from "next/link"
import { useEffect } from "react"
import { useBoard, useMarkEvidenceSeen, useTask } from "../hooks/use-board"
import type { Task } from "../types"
import { TaskActivity } from "./task-activity"
import { TaskAgentCard } from "./task-agent-card"
import { TaskChanges } from "./task-changes"
import { TaskChips } from "./task-chips"
import { TaskComposer, useLocalComments } from "./task-composer"
import { TaskCriteria } from "./task-criteria"
import { PropertyList, inspectorProperties } from "./task-properties"
import { TaskRuns } from "./task-runs"
import { TaskSubtasks } from "./task-subtasks"
import { TaskTimelinePanel } from "./task-timeline"
import { ProjectDot } from "./project-dot"

const taskHref = (id: string) => `/dashboard/board/tasks/${id}`

function Count({ n }: { n: number }) {
  return n > 0 ? <span className="rounded-full bg-muted px-1.5 text-xs font-semibold text-muted-foreground">{n}</span> : null
}

function CloseButton() {
  return (
    <SheetClose render={<Button size="icon-xs" variant="ghost" type="button" aria-label="Close" />}>
      <X aria-hidden="true" />
    </SheetClose>
  )
}

function Header({ task, id }: { task?: Task; id: string }) {
  const { data: board } = useBoard()
  const project = board?.projects.find((p) => p.id === task?.projectId)
  return (
    <div className="flex items-center gap-2 text-xs text-muted-foreground">
      <span className="font-mono font-semibold text-foreground">{id}</span>
      {project && (
        <span className="flex items-center gap-1">
          <ProjectDot color={project.color} />
          {project.name}
        </span>
      )}
      <span className="flex-1" />
      <Button size="xs" variant="ghost" className="text-link" render={<Link href={taskHref(id)} />}>
        Open full page <Maximize2 aria-hidden="true" className="size-3" />
      </Button>
      <CloseButton />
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
  const { mutate: markSeen } = useMarkEvidenceSeen()
  const unseen = task.evidence !== undefined && !task.evidence.seen
  // Opening the packet is what counts as seeing it; then the card offers Looks right.
  useEffect(() => {
    if (unseen) markSeen(task.id)
  }, [unseen, task.id, markSeen])
  const { posted, post } = useLocalComments()
  const project = board?.projects.find((p) => p.id === task.projectId)
  const stageCount = board?.tasks.filter((t) => t.stage === task.stage).length
  const activity = [...posted, ...task.activity]

  return (
    <>
      <div className="flex flex-col gap-2.5 border-b p-4 pb-3">
        <Header task={task} id={task.id} />
        <SheetTitle className="text-base font-bold leading-snug">{task.title}</SheetTitle>
        <TaskChips task={task} project={project} />
        <TaskAgentCard task={task} />
      </div>
      <Tabs defaultValue="details" className="min-h-0 flex-1 gap-0">
        <TabsList variant="line" className="w-full justify-start gap-4 border-b px-4">
          <TabsTrigger value="details" className="flex-none">Details</TabsTrigger>
          <TabsTrigger value="activity" className="flex-none">Activity <Count n={activity.length} /></TabsTrigger>
          <TabsTrigger value="runs" className="flex-none">Runs <Count n={task.runs.length} /></TabsTrigger>
          <TabsTrigger value="changes" className="flex-none">Changes <Count n={task.changes.length} /></TabsTrigger>
          <TabsTrigger value="timeline" className="flex-none">Timeline</TabsTrigger>
        </TabsList>
        <div className="min-h-0 flex-1 overflow-y-auto">
          <TabsContent value="details" className="flex flex-col gap-4 p-3">
            <PropertyList items={inspectorProperties(task, stageCount)} columns={2} />
            <div className="flex flex-col gap-4 px-2">
              <TaskCriteria criteria={task.criteria} />
              <TaskSubtasks subtasks={task.subtasks} />
              <section className="flex flex-col gap-1">
                <h3 className="text-xs font-semibold">Description</h3>
                {task.description ? <p className="text-sm text-muted-foreground">{task.description}</p> : <p className="text-xs text-muted-foreground">No description yet</p>}
              </section>
            </div>
          </TabsContent>
          <TabsContent value="activity" className="p-4"><TaskActivity items={activity} /></TabsContent>
          <TabsContent value="runs" className="p-4"><TaskRuns runs={task.runs} /></TabsContent>
          <TabsContent value="changes" className="p-4"><TaskChanges changes={task.changes} /></TabsContent>
          <TabsContent value="timeline" className="flex flex-col gap-4 p-4">
            <TaskTimelinePanel task={task} />
            <Link href={taskHref(task.id)} className="text-xs text-link hover:underline">
              Every event, with times: Open full page
            </Link>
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

/** The right-side panel beside the board (Esc and the close button leave it). Details, Activity, Runs, Changes, Timeline. */
export function TaskInspector({ taskId, onClose }: { taskId: string | null; onClose: () => void }) {
  return (
    <Sheet open={Boolean(taskId)} onOpenChange={(open) => !open && onClose()} modal={false}>
      <SheetContent
        side="right"
        showCloseButton={false}
        showOverlay={false}
        className="w-full gap-0 bg-background data-[side=right]:sm:max-w-[480px] data-[side=right]:w-full"
      >
        {taskId && <Body taskId={taskId} />}
      </SheetContent>
    </Sheet>
  )
}
