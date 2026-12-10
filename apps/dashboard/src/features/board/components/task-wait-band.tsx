"use client"

import { Button } from "@hardness/ui/components/button"
import { toast } from "@hardness/ui/components/sonner"
import { MessageSquare } from "lucide-react"
import { useAnswerAgent } from "../hooks/use-board"
import type { Task } from "../types"
import { comesLater } from "./task-run-strip"

/** "phase 2 of 4, tests" → its number, count and name. */
export function parsePhase(phase: string): { i: number; n: number; name?: string } | undefined {
  const m = /phase (\d+) of (\d+)(?:,\s*(.+))?/.exec(phase)
  return m ? { i: Number(m[1]), n: Number(m[2]), name: m[3] } : undefined
}

/** What an agent waits on you for: the amber header, the reason, Allow / Deny, and where to see the session. */
export function TaskWaitBand({ task }: { task: Task }) {
  const answer = useAnswerAgent()
  if (task.state !== "waiting") return null
  const phase = task.agent ? parsePhase(task.agent.phase) : undefined
  const reply = (a: "allow" | "deny") =>
    answer.mutate({ id: task.id, answer: a }, { onError: (e) => toast.error(e instanceof Error ? e.message : "That didn't work") })

  return (
    <section aria-label="Waiting on you" className="overflow-hidden rounded-[9px] ring-[1.5px] ring-state-approval">
      <header className="flex items-center gap-1.5 bg-state-approval px-2.5 py-1 text-[10.5px] text-black/85">
        <b className="font-semibold">Waiting on you</b>
        {phase?.name && <span>· {phase.name}</span>}
        <span className="flex-1" />
        {phase && (
          <span>
            phase {phase.i} of {phase.n}
          </span>
        )}
      </header>
      <div className="flex flex-col gap-2 bg-card p-2.5">
        {task.ask && <p className="text-xs font-medium">{task.ask}</p>}
        <div className="flex items-center gap-1.5">
          <Button size="xs" type="button" disabled={answer.isPending} onClick={() => reply("allow")}>
            Allow
          </Button>
          <Button size="xs" variant="secondary" type="button" disabled={answer.isPending} onClick={() => reply("deny")}>
            Deny
          </Button>
        </div>
        <Button size="xs" variant="outline" type="button" className="self-start" onClick={comesLater("Opening Sessions")}>
          <MessageSquare aria-hidden="true" /> Open in Sessions
        </Button>
      </div>
    </section>
  )
}
