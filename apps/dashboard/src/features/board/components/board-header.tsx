"use client"

import type { Board } from "../types"

/** STUB — Board view implementer replaces this. Canvas: the board header. */
export function BoardHeader({ board, onNewTask }: { board: Board; onNewTask: () => void }) {
  return (
    <div className="flex items-center justify-between">
      <h2 className="text-xl font-bold">Everything</h2>
      <button type="button" onClick={onNewTask}>New task</button>
      <span className="sr-only">{board.tasks.length}</span>
    </div>
  )
}
