"use client"

import { Breadcrumb, BreadcrumbItem, BreadcrumbLink, BreadcrumbList, BreadcrumbPage, BreadcrumbSeparator } from "@hardness/ui/components/breadcrumb"
import { Button } from "@hardness/ui/components/button"
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuSeparator, DropdownMenuTrigger } from "@hardness/ui/components/dropdown-menu"
import { Skeleton } from "@hardness/ui/components/skeleton"
import { toast } from "@hardness/ui/components/sonner"
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@hardness/ui/components/tabs"
import { ArrowLeft, ChevronDown, ChevronUp, Link2, MoreHorizontal } from "lucide-react"
import Link from "next/link"
import { useRouter } from "next/navigation"
import { useEffect } from "react"
import { useBoard, useDeleteTasks, useRestoreTasks, useSetDone, useTask } from "../hooks/use-board"
import type { Task } from "../types"
import { ProjectDot } from "./project-dot"
import { TaskActivity } from "./task-activity"
import { TaskChanges } from "./task-changes"
import { TaskChips } from "./task-chips"
import { TaskComposer, useLocalComments } from "./task-composer"
import { TaskCriteria } from "./task-criteria"
import { TaskDescription } from "./task-description"
import { TaskPropertiesRail } from "./task-properties"
import { TaskRunStrip, canStart, comesLater } from "./task-run-strip"
import { TaskRuns } from "./task-runs"
import { TaskSubtasks } from "./task-subtasks"
import { TaskTitle } from "./task-title"

const BOARD = "/dashboard/board"
const taskHref = (id: string) => `${BOARD}/tasks/${id}`

function Count({ n }: { n: number }) {
  return n > 0 ? <span className="rounded-full bg-muted px-1.5 text-xs font-semibold text-muted-foreground">{n}</span> : null
}

const isEditable = (el: EventTarget | null) =>
  el instanceof HTMLElement && (el.isContentEditable || ["INPUT", "TEXTAREA", "SELECT"].includes(el.tagName))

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

/** ⋯ More: Mark done, Open the pull request, Save as template, Delete (and back to the board, with Undo). */
function MoreMenu({ task }: { task: Task }) {
  const router = useRouter()
  const setDone = useSetDone()
  const del = useDeleteTasks()
  const restore = useRestoreTasks()
  const done = task.stage === "done"

  const remove = () => {
    del.mutate([task.id], {
      onSuccess: (removed) =>
        toast(`Deleted ${task.id}`, { action: { label: "Undo", onClick: () => restore.mutate(removed) } }),
      onError: (e) => toast.error(e instanceof Error ? e.message : "That didn't work"),
    })
    router.push(BOARD)
  }

  return (
    <DropdownMenu>
      <DropdownMenuTrigger render={<Button size="icon-xs" variant="ghost" type="button" aria-label="More" title="More" />}>
        <MoreHorizontal aria-hidden="true" />
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end" className="w-auto min-w-48">
        <DropdownMenuItem
          onClick={() => setDone.mutate({ id: task.id, done: !done }, { onError: (e) => toast.error(e instanceof Error ? e.message : "That didn't work") })}
        >
          {done ? "Mark as not done" : "Mark done"}
        </DropdownMenuItem>
        {task.pr && <DropdownMenuItem onClick={comesLater("Opening a pull request")}>Open pull request #{task.pr.number}</DropdownMenuItem>}
        <DropdownMenuItem onClick={comesLater("Saving a template")}>Save as template</DropdownMenuItem>
        <DropdownMenuSeparator />
        <DropdownMenuItem variant="destructive" onClick={remove}>
          Delete
        </DropdownMenuItem>
      </DropdownMenuContent>
    </DropdownMenu>
  )
}

function Band({ id, task, prev, next, position }: { id: string; task?: Task; prev?: string; next?: string; position?: string }) {
  const { data: board } = useBoard()
  const project = board?.projects.find((p) => p.id === task?.projectId)
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(window.location.href)
      toast("Link copied")
    } catch {
      toast.error("Couldn't copy the link")
    }
  }
  return (
    <header className="flex h-13 shrink-0 flex-wrap items-center gap-2 border-b px-4 text-sm">
      <Button size="icon-xs" variant="ghost" aria-label="Back to the board" title="Back to the board (esc)" render={<Link href={BOARD} />}>
        <ArrowLeft aria-hidden="true" />
      </Button>
      <Breadcrumb aria-label="Breadcrumb">
        <BreadcrumbList className="gap-2 text-[12.5px]">
          <BreadcrumbItem>
            <BreadcrumbLink render={<Link href={BOARD} />}>Board</BreadcrumbLink>
          </BreadcrumbItem>
          {project && (
            <>
              <BreadcrumbSeparator>/</BreadcrumbSeparator>
              <BreadcrumbItem className="gap-1.5">
                <ProjectDot color={project.color} />
                {project.name}
              </BreadcrumbItem>
            </>
          )}
          <BreadcrumbSeparator>/</BreadcrumbSeparator>
          <BreadcrumbItem>
            <BreadcrumbPage className="font-mono text-xs font-semibold">{id}</BreadcrumbPage>
          </BreadcrumbItem>
        </BreadcrumbList>
      </Breadcrumb>
      <span className="flex-1" />
      {position && <span className="text-xs tabular-nums text-muted-foreground">{position}</span>}
      <NavButton label="Previous task" href={prev && taskHref(prev)}>
        <ChevronUp aria-hidden="true" />
      </NavButton>
      <NavButton label="Next task" href={next && taskHref(next)}>
        <ChevronDown aria-hidden="true" />
      </NavButton>
      <Button size="icon-xs" variant="ghost" aria-label="Copy link" title="Copy link" type="button" onClick={copy}>
        <Link2 aria-hidden="true" />
      </Button>
      {task && <MoreMenu task={task} />}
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
      <section className="flex min-w-0 flex-1 flex-col gap-[18px] px-4 py-5 sm:px-6 lg:overflow-y-auto lg:px-10 lg:py-[22px]">
        <div className="flex flex-col gap-2.5">
          <h1 className="text-[22px] font-bold leading-tight">
            <TaskTitle title={task.title} />
          </h1>
          <TaskChips task={task} project={project} full />
        </div>
        <TaskRunStrip task={task} variant="full" />
        <TaskDescription text={task.description} />
        <TaskCriteria criteria={task.criteria} description={task.description} />
        <TaskSubtasks subtasks={task.subtasks} meter />
        <Tabs defaultValue="activity" className="gap-3">
          <TabsList variant="line" className="w-full justify-start gap-4 border-b">
            <TabsTrigger value="activity" className="flex-none">
              Activity
            </TabsTrigger>
            <TabsTrigger value="comments" className="flex-none">
              Comments <Count n={comments.length} />
            </TabsTrigger>
            <TabsTrigger value="runs" className="flex-none">
              Runs <Count n={task.runs.length} />
            </TabsTrigger>
            <TabsTrigger value="changes" className="flex-none">
              Changes <Count n={task.changes.length} />
            </TabsTrigger>
          </TabsList>
          <TabsContent value="activity">
            <TaskActivity items={activity} />
          </TabsContent>
          <TabsContent value="comments">
            <TaskActivity items={activity} only="comment" />
          </TabsContent>
          <TabsContent value="runs">
            <TaskRuns runs={task.runs} onStartAnother={canStart(task, project) ? comesLater("Starting a run") : undefined} />
          </TabsContent>
          <TabsContent value="changes">
            <TaskChanges changes={task.changes} />
          </TabsContent>
        </Tabs>
        <TaskComposer onPost={post} />
      </section>
      <aside aria-label="Properties" className="shrink-0 border-t px-5 py-4 lg:w-80 lg:overflow-y-auto lg:border-l lg:border-t-0">
        <TaskPropertiesRail task={task} project={project} stageCount={stageCount} />
      </aside>
    </div>
  )
}

/** The full task page: the notch's, with no stage strip and no Timeline. Esc goes back to the board. */
export function TaskDetailScreen({ taskId }: { taskId: string }) {
  const router = useRouter()
  const { data: task, isPending } = useTask(taskId)
  const { data: board } = useBoard()
  const open = board?.tasks.filter((t) => t.stage !== "done") ?? []
  const idx = open.findIndex((t) => t.id === taskId)
  const nav = idx === -1 ? {} : { prev: open[idx - 1]?.id, next: open[idx + 1]?.id, position: `${idx + 1} of ${open.length}` }

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "Escape" || e.defaultPrevented || isEditable(e.target)) return
      // A menu or list that is open takes the key first.
      if (document.querySelector('[role="menu"], [role="listbox"]')) return
      router.push(BOARD)
    }
    document.addEventListener("keydown", onKey)
    return () => document.removeEventListener("keydown", onKey)
  }, [router])

  return (
    <div className="flex h-full min-h-0 flex-col bg-background">
      <Band id={taskId} task={task ?? undefined} {...nav} />
      {isPending ? (
        <div role="status" aria-label="Loading task" className="flex flex-col gap-3 p-6">
          <Skeleton className="h-7 w-1/2" />
          <Skeleton className="h-6 w-1/3" />
          <Skeleton className="h-24 w-full" />
        </div>
      ) : task ? (
        <Content key={task.id} task={task} />
      ) : (
        <div className="flex flex-col items-start gap-2 p-6">
          <h1 className="text-base font-semibold">Task not found</h1>
          <p className="text-sm text-muted-foreground">There is no task {taskId} on the board.</p>
          <Button size="sm" variant="secondary" render={<Link href={BOARD} />}>
            Back to the board
          </Button>
        </div>
      )}
    </div>
  )
}
