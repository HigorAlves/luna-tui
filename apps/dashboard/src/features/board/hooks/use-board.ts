"use client"

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query"
import { type NewTaskInput, boardService } from "../services/board-service"
import type { Board, StageId } from "../types"

export const boardKeys = {
  board: ["board"] as const,
  task: (id: string) => ["board", "task", id] as const,
  repos: ["board", "repos"] as const,
}

export function useBoard() {
  return useQuery({ queryKey: boardKeys.board, queryFn: () => boardService.getBoard() })
}

export function useTask(id: string | null) {
  return useQuery({
    queryKey: boardKeys.task(id ?? ""),
    queryFn: () => boardService.getTask(id as string),
    enabled: Boolean(id),
  })
}

/** Moves a card, showing the move at once and rolling back if it fails. */
export function useMoveTask() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({ id, stage }: { id: string; stage: StageId }) => boardService.moveTask(id, stage),
    onMutate: async ({ id, stage }) => {
      await qc.cancelQueries({ queryKey: boardKeys.board })
      const previous = qc.getQueryData<Board>(boardKeys.board)
      if (previous) {
        qc.setQueryData<Board>(boardKeys.board, {
          ...previous,
          tasks: previous.tasks.map((t) => (t.id === id ? { ...t, stage } : t)),
        })
      }
      return { previous }
    },
    onError: (_e, _v, ctx) => ctx?.previous && qc.setQueryData(boardKeys.board, ctx.previous),
    onSettled: (_d, _e, { id }) => {
      qc.invalidateQueries({ queryKey: boardKeys.board })
      qc.invalidateQueries({ queryKey: boardKeys.task(id) })
    },
  })
}

export function useCreateTask() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (input: NewTaskInput) => boardService.createTask(input),
    onSuccess: () => qc.invalidateQueries({ queryKey: boardKeys.board }),
  })
}

export function useFoundRepos(enabled: boolean) {
  return useQuery({ queryKey: boardKeys.repos, queryFn: () => boardService.findRepos(), enabled })
}

/** Allow or Deny what an agent asks. */
export function useAnswerAgent() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({ id, answer }: { id: string; answer: "allow" | "deny" }) => boardService.answerAgent(id, answer),
    onSettled: (_d, _e, { id }) => {
      qc.invalidateQueries({ queryKey: boardKeys.board })
      qc.invalidateQueries({ queryKey: boardKeys.task(id) })
    },
  })
}

export function useMarkEvidenceSeen() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) => boardService.markEvidenceSeen(id),
    onSuccess: (_d, id) => {
      qc.invalidateQueries({ queryKey: boardKeys.board })
      qc.invalidateQueries({ queryKey: boardKeys.task(id) })
    },
  })
}
