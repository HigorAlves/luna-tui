import { Button } from "@hardness/ui/components/button"
import { CircularProgress } from "@hardness/ui/components/circular-progress"
import { cn } from "@hardness/ui/lib/utils"
import type { Task } from "../types"

/** "$1.42" or "$5". */
export const usd = (n: number) => (Number.isInteger(n) ? `$${n}` : `$${n.toFixed(2)}`)

/** What the agent is doing, with Open session (and Stop on the full page). Nothing without an agent. */
export function TaskAgentCard({ task, variant = "compact", onStop }: { task: Task; variant?: "compact" | "full"; onStop?: () => void }) {
  const agent = task.agent
  if (!agent) return null
  const waiting = task.state === "waiting"
  const harness = task.runs[0]?.harness ?? "The agent"
  const spent = `${usd(agent.spentUsd)} of ${usd(agent.budgetUsd)}`

  return (
    <section
      aria-label="Agent"
      className={cn(
        "flex items-center gap-3 rounded-lg bg-card ring-2",
        waiting ? "ring-state-approval" : "ring-state-working",
        variant === "full" ? "px-3.5 py-3" : "px-3 py-2",
      )}
    >
      <CircularProgress
        aria-label="Agent progress"
        value={Math.round(agent.progress * 100)}
        size={variant === "full" ? 24 : 18}
        thickness={3}
        className={waiting ? "text-state-approval" : "text-state-working"}
      />
      {variant === "full" ? (
        <div className="min-w-0 flex-1">
          <p className="text-sm font-semibold">
            {harness} is {agent.label.toLowerCase()} · {agent.phase}
          </p>
          <p className="text-xs text-muted-foreground">
            {agent.step} · {agent.elapsed} · {spent}
          </p>
        </div>
      ) : (
        <p className="min-w-0 flex-1 text-xs">
          <b>{agent.label}</b> · {agent.phase.split(",")[0]} · {spent}
        </p>
      )}
      <Button size="xs" variant="secondary" type="button">
        Open session
      </Button>
      {variant === "full" && (
        <Button size="xs" variant="secondary" type="button" onClick={onStop}>
          Stop
        </Button>
      )}
    </section>
  )
}
