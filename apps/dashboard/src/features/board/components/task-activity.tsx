import type { ActivityItem } from "../types"
import { ActorAvatar } from "./actor-avatar"

/** Events and comments, newest first. `only="comment"` is the Comments tab. */
export function TaskActivity({ items, only }: { items: ActivityItem[]; only?: ActivityItem["kind"] }) {
  const shown = only ? items.filter((i) => i.kind === only) : items
  if (shown.length === 0) return <p className="text-xs text-muted-foreground">{only === "comment" ? "No comments yet" : "Nothing yet"}</p>
  return (
    <ul className="flex flex-col gap-3">
      {shown.map((i) => (
        <li key={i.id} className="flex items-start gap-2 text-sm">
          <ActorAvatar actor={i.actor} className="mt-0.5" />
          <div className="min-w-0 flex-1">
            {i.kind === "comment" ? (
              <>
                <b>{i.actor.name}</b>
                <p className="mt-0.5 rounded-md bg-card px-2.5 py-1.5 ring-1 ring-border">{i.text}</p>
              </>
            ) : (
              <p>
                <b>{i.actor.name}</b> {i.text}
              </p>
            )}
          </div>
          <time className="shrink-0 text-xs text-muted-foreground">{i.at}</time>
        </li>
      ))}
    </ul>
  )
}
