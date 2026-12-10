"use client"

/** STUB — Creation implementer replaces this. Canvas: Repo discovery (New project). */
export function NewProjectDialog({ open, onOpenChange }: { open: boolean; onOpenChange: (open: boolean) => void }) {
  if (!open) return null
  return (
    <div role="dialog" aria-label="New project">
      <button type="button" onClick={() => onOpenChange(false)}>Cancel</button>
    </div>
  )
}
