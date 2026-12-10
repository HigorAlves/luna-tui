"use client"

import { Dialog, DialogContent, DialogDescription, DialogTitle } from "@hardness/ui/components/dialog"
import { useState } from "react"
import { NewTaskForm, type NewTaskKept } from "./new-task-form"

const FRESH: NewTaskKept = { projectId: null, priority: "none" }

/**
 * Canvas: Task: New task. One sheet in the task page's look; new cards always land in Intake (or Triage, with
 * Create and triage). Create more keeps the sheet for the next one, with project and priority kept.
 */
export function NewTaskDialog({
  open,
  onOpenChange,
  defaultProjectId = null,
}: {
  open: boolean
  onOpenChange: (open: boolean) => void
  /** The project it opens on: the one the board is filtered to, else the first with a folder. */
  defaultProjectId?: string | null
}) {
  const fresh: NewTaskKept = { ...FRESH, projectId: defaultProjectId }
  const [createMore, setCreateMore] = useState(false)
  const [kept, setKept] = useState<NewTaskKept | null>(null)
  const [round, setRound] = useState(0)

  return (
    <Dialog
      open={open}
      onOpenChange={(o) => {
        if (!o) {
          setKept(null)
          setRound(0)
        }
        onOpenChange(o)
      }}
    >
      <DialogContent size="xl" showCloseButton={false} className="flex max-h-[min(90dvh,860px)] flex-col gap-0 overflow-hidden p-0 sm:max-w-[640px]">
        <DialogTitle className="sr-only">New task</DialogTitle>
        <DialogDescription className="sr-only">Lands in Intake. Type a title; tokens fill the chips.</DialogDescription>
        {open && (
          <NewTaskForm
            key={round}
            initial={kept ?? fresh}
            createMore={createMore}
            onCreateMoreChange={setCreateMore}
            onCancel={() => onOpenChange(false)}
            onCreated={(next) => {
              if (createMore) {
                setKept(next)
                setRound((r) => r + 1)
              } else onOpenChange(false)
            }}
          />
        )}
      </DialogContent>
    </Dialog>
  )
}
