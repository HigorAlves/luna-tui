"use client"

/** STUB — Creation implementer replaces this. Canvas: Task — New task. */
export function NewTaskDialog({ open, onOpenChange }: { open: boolean; onOpenChange: (open: boolean) => void }) {
  if (!open) return null
  return (
    <div role="dialog" aria-label="New task">
      <button type="button" onClick={() => onOpenChange(false)}>Cancel</button>
    </div>
  )
}
