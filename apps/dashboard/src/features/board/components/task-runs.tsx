import { Button } from "@hardness/ui/components/button"
import { cn } from "@hardness/ui/lib/utils"
import type { Run } from "../types"
import { usd } from "./task-run-strip"

const STATUS: Record<Run["status"], { label: string; className: string }> = {
  running: { label: "Running", className: "bg-state-working/15 text-state-working-text" },
  finished: { label: "Finished", className: "bg-state-finished/15 text-state-finished-text" },
  failed: { label: "Failed", className: "bg-state-error/15 text-state-error-text" },
  stopped: { label: "Stopped", className: "bg-state-idle/15 text-state-idle-text" },
}

/** The runs, newest first, and "Start another run" under them (when the card can be started). */
export function TaskRuns({ runs, onStartAnother }: { runs: Run[]; onStartAnother?: () => void }) {
  return (
    <div className="flex flex-col gap-2">
      {runs.length === 0 && <p className="text-xs text-muted-foreground">No runs yet.</p>}
      <ul className="flex flex-col gap-2">
      {runs.map((r) => (
        <li key={r.id} className="flex items-center gap-3 rounded-md bg-card px-3 py-2 text-sm ring-1 ring-border">
          <div className="min-w-0 flex-1">
            <p className="font-medium">{r.label}</p>
            <p className="text-xs text-muted-foreground">
              {r.harness} · {r.model}
            </p>
          </div>
          <div className="text-right text-xs text-muted-foreground">
            <p>
              {r.startedAt} · {r.duration}
            </p>
            <p>{usd(r.costUsd)}</p>
          </div>
          <span className={cn("rounded-xs px-1.5 py-0.5 text-xs font-semibold", STATUS[r.status].className)}>{STATUS[r.status].label}</span>
        </li>
      ))}
      </ul>
      {onStartAnother && (
        <Button size="xs" variant="secondary" type="button" className="mt-1 self-start" onClick={onStartAnother}>
          Start another run
        </Button>
      )}
    </div>
  )
}
