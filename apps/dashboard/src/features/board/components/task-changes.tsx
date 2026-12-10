import type { Change } from "../types"

export function TaskChanges({ changes }: { changes: Change[] }) {
  if (changes.length === 0) return <p className="text-xs text-muted-foreground">No files changed by its runs yet.</p>
  const added = changes.reduce((n, c) => n + c.added, 0)
  const removed = changes.reduce((n, c) => n + c.removed, 0)
  return (
    <div className="flex flex-col gap-2">
      <p className="text-xs text-muted-foreground">
        {changes.length} {changes.length === 1 ? "file" : "files"} · <span className="text-state-finished-text">+{added}</span>{" "}
        <span className="text-state-error-text">−{removed}</span>
      </p>
      <ul className="flex flex-col gap-1">
        {changes.map((c) => (
          <li key={c.path} className="flex items-center gap-3 rounded-sm px-2 py-1.5 text-xs hover:bg-muted">
            <span className="min-w-0 flex-1 truncate font-mono" title={c.path}>
              {c.path}
            </span>
            <span className="font-mono text-state-finished-text">+{c.added}</span>
            <span className="font-mono text-state-error-text">−{c.removed}</span>
          </li>
        ))}
      </ul>
    </div>
  )
}
