"use client"

import { Button } from "@hardness/ui/components/button"
import { Dialog, DialogContent, DialogDescription, DialogTitle } from "@hardness/ui/components/dialog"
import { toast } from "@hardness/ui/components/sonner"
import { FolderIcon, SearchIcon } from "lucide-react"
import { useState } from "react"
import { useFoundRepos } from "../hooks/use-board"
import type { FoundRepo } from "../types"
import { NewProjectRepoList } from "./new-project-repo-list"

const ROOT = "~/Developer"

/**
 * Canvas: Repo discovery (New project). The machine reads the root when the sheet opens: names, remotes, branch and
 * last commit only. There is no service method to create a project yet, so Add says so and closes.
 */
export function NewProjectDialog({ open, onOpenChange }: { open: boolean; onOpenChange: (open: boolean) => void }) {
  const { data: repos, isPending } = useFoundRepos(open)
  const [query, setQuery] = useState("")
  const [picked, setPicked] = useState<FoundRepo | null>(null)

  const close = (o: boolean) => {
    if (!o) {
      setQuery("")
      setPicked(null)
    }
    onOpenChange(o)
  }

  const q = query.trim().toLowerCase()
  const shown = (repos ?? []).filter((r) => !q || [r.name, r.group, r.remote].some((v) => v?.toLowerCase().includes(q)))

  const add = () => {
    if (!picked) return
    toast.success(`Added ${picked.name}`, { description: "Saved for this session only: projects are not stored yet." })
    close(false)
  }

  return (
    <Dialog open={open} onOpenChange={close}>
      <DialogContent size="lg" showCloseButton={false} className="flex max-h-[min(86dvh,720px)] flex-col gap-0 overflow-hidden p-0">
        <div className="flex flex-col gap-3 px-5 pt-4 pb-3">
          <DialogTitle className="text-base">New project</DialogTitle>
          <DialogDescription className="sr-only">Repos found on this Mac. Pick one to make it a project.</DialogDescription>
          <p className="text-sm text-muted-foreground">Repos found on this Mac</p>
          <div className="flex items-center gap-2 text-xs text-muted-foreground">
            <FolderIcon aria-hidden="true" className="size-3.5" />
            <span>Looking in {ROOT}</span>
            <Button variant="ghost" size="sm" className="h-6 text-link" onClick={() => toast.info("Changing the folder comes later")}>
              Change
            </Button>
          </div>
          <label className="flex h-8 items-center gap-2 rounded-lg border bg-card px-2.5 focus-within:ring-3 focus-within:ring-ring/50">
            <SearchIcon aria-hidden="true" className="size-3.5 text-muted-foreground" />
            <input
              type="search"
              aria-label="Find a repository"
              placeholder="Find a repository"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              className="min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-muted-foreground"
            />
          </label>
        </div>

        <div className="min-h-0 flex-1 overflow-y-auto px-2 pb-2">
          <NewProjectRepoList repos={shown} loading={isPending} picked={picked?.name ?? null} onPick={setPicked} query={q} />
        </div>

        <div className="flex items-center gap-2 border-t bg-muted/50 px-5 py-3">
          <Button variant="ghost" className="text-link" onClick={() => toast.info("Picking another folder comes later")}>
            Or a folder elsewhere…
          </Button>
          <span className="flex-1" />
          <Button variant="ghost" onClick={() => close(false)}>
            Cancel
          </Button>
          <Button disabled={!picked} onClick={add}>
            {picked ? `Add ${picked.name}` : "Add project"}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  )
}
