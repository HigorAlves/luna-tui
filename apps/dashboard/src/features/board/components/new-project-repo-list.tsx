"use client"

import { cn } from "@hardness/ui/lib/utils"
import { CheckIcon, GitBranchIcon } from "lucide-react"
import type { FoundRepo } from "../types"

const detail = (r: FoundRepo) => [r.remote ?? "no remote", r.branch, r.lastCommit].filter(Boolean).join(" · ")

/** The repos grouped by their folder, as one radio group: a pick is one repo. */
export function NewProjectRepoList({
  repos,
  loading,
  picked,
  onPick,
  query,
}: {
  repos: FoundRepo[]
  loading: boolean
  picked: string | null
  onPick: (repo: FoundRepo) => void
  query: string
}) {
  if (loading) return <p className="px-3 py-6 text-center text-sm text-muted-foreground">Looking for repositories…</p>
  if (repos.length === 0)
    return (
      <p className="px-3 py-6 text-center text-sm text-muted-foreground">
        {query ? `No repository matches "${query}".` : "No repositories found in this folder."}
      </p>
    )

  const groups = [...new Set(repos.map((r) => r.group ?? ""))]
  return (
    <div role="radiogroup" aria-label="Repositories" className="flex flex-col gap-2">
      {groups.map((g) => (
        <div key={g} className="flex flex-col gap-px">
          {g && <div className="px-3 py-1 text-xs font-medium text-muted-foreground">{g}/</div>}
          {repos
            .filter((r) => (r.group ?? "") === g)
            .map((r) => {
              const selected = picked === r.name
              return (
                // biome-ignore lint/a11y/useSemanticElements: a row of buttons keeps the focus ring and disabled state
                <button
                  key={`${g}/${r.name}`}
                  type="button"
                  role="radio"
                  aria-checked={selected}
                  disabled={r.alreadyProject}
                  onClick={() => onPick(r)}
                  className={cn(
                    "flex w-full items-center gap-3 rounded-lg px-3 py-2 text-left outline-none focus-visible:ring-2 focus-visible:ring-ring/50",
                    selected ? "bg-accent" : "hover:bg-accent/60",
                    r.alreadyProject && "cursor-not-allowed opacity-60 hover:bg-transparent",
                  )}
                >
                  <GitBranchIcon aria-hidden="true" className="size-4 shrink-0 text-muted-foreground" />
                  <span className="flex min-w-0 flex-1 flex-col">
                    <span className="truncate text-sm font-medium">{r.name}</span>
                    <span className="truncate text-xs text-muted-foreground">{r.alreadyProject ? "already a project" : detail(r)}</span>
                  </span>
                  {selected && <CheckIcon aria-hidden="true" className="size-4 text-primary" />}
                </button>
              )
            })}
        </div>
      ))}
    </div>
  )
}
