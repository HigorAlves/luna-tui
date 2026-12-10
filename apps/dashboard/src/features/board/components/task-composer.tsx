"use client"

import { Textarea } from "@hardness/ui/components/textarea"
import { useState } from "react"
import type { ActivityItem } from "../types"

const YOU = { kind: "you", name: "You", initials: "HA" } as const

/** Comments posted in this session. Local state only: the service has no method for comments yet. */
export function useLocalComments() {
  const [posted, setPosted] = useState<ActivityItem[]>([])
  const post = (text: string, toAgent: boolean) =>
    setPosted((all) => [
      { id: `local-${all.length + 1}`, actor: YOU, text: toAgent ? text : `Note: ${text}`, at: "now", kind: "comment" },
      ...all,
    ])
  return { posted, post }
}

/** Enter sends to the agent, Alt+Enter leaves a note only, Shift+Enter is a new line. */
export function TaskComposer({ onPost }: { onPost: (text: string, toAgent: boolean) => void }) {
  const [text, setText] = useState("")
  return (
    <div className="flex items-end gap-2 rounded-lg bg-card px-2.5 py-2 ring-1 ring-border focus-within:ring-2 focus-within:ring-ring/50">
      <Textarea
        aria-label="Comment"
        placeholder="Comment, or tell the agent…"
        rows={1}
        value={text}
        onChange={(e) => setText(e.target.value)}
        onKeyDown={(e) => {
          if (e.key !== "Enter" || e.shiftKey || e.nativeEvent.isComposing) return
          e.preventDefault()
          const value = text.trim()
          if (!value) return
          onPost(value, !e.altKey)
          setText("")
        }}
        className="min-h-0 flex-1 resize-none border-0 bg-transparent p-0 text-sm shadow-none focus-visible:ring-0 dark:bg-transparent"
      />
      <span className="hidden shrink-0 text-xs text-muted-foreground sm:inline">↩ to the agent · ⌥↩ note only</span>
    </div>
  )
}
