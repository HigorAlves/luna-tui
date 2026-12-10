"use client"

/** STUB — Task implementer replaces this. Canvas: Task — the inspector beside the board. */
export function TaskInspector({ taskId, onClose }: { taskId: string | null; onClose: () => void }) {
  if (!taskId) return null
  return (
    <aside className="fixed inset-y-0 right-0 w-[440px] border-l bg-background p-4">
      <button type="button" onClick={onClose}>Close</button>
      <p>{taskId}</p>
    </aside>
  )
}
