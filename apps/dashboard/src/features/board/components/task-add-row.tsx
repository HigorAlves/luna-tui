"use client"

import { Plus } from "lucide-react"
import { useState } from "react"

/** The inline "Add a …" line under a list: type, Enter adds, the field stays for the next one. */
export function TaskAddRow({ label, onAdd }: { label: string; onAdd: (text: string) => void }) {
  const [draft, setDraft] = useState("")
  return (
    <div className="flex items-center gap-2">
      <Plus aria-hidden="true" className="size-3.5 shrink-0 text-muted-foreground" />
      <input
        aria-label={label}
        placeholder={label}
        value={draft}
        onChange={(e) => setDraft(e.target.value)}
        onKeyDown={(e) => {
          if (e.key !== "Enter" || e.nativeEvent.isComposing) return
          const text = draft.trim()
          if (text) onAdd(text)
          setDraft("")
        }}
        className="h-7 min-w-0 flex-1 rounded-sm bg-transparent px-1 text-sm outline-none placeholder:text-muted-foreground focus-visible:ring-2 focus-visible:ring-ring/50"
      />
    </div>
  )
}
