"use client"

import type { Board } from "../types"

/** STUB — Board view implementer replaces this. Canvas: the eight stage columns. */
export function BoardColumns({ board, onOpenTask }: { board: Board; onOpenTask: (id: string) => void }) {
  return (
    <ul className="grid gap-1">
      {board.tasks.map((t) => (
        <li key={t.id}>
          <button type="button" onClick={() => onOpenTask(t.id)}>
            {t.id} {t.title} ({t.stage})
          </button>
        </li>
      ))}
    </ul>
  )
}
