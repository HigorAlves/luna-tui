"use client"

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query"
import { type NewTaskInput, type Removed, boardService } from "../services/board-service"
import type { Board, Priority, StageId } from "../types"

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

/** A card action that changes one task, then refreshes the board and that task. */
function useTaskAction<V extends { id: string }>(run: (v: V) => Promise<unknown>) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: run,
    onSettled: (_d, _e, v) => {
      qc.invalidateQueries({ queryKey: boardKeys.board })
      qc.invalidateQueries({ queryKey: boardKeys.task(v.id) })
    },
  })
}

export const useApprove = () => useTaskAction(({ id }: { id: string }) => boardService.approve(id))
export const useLooksRight = () => useTaskAction(({ id }: { id: string }) => boardService.looksRight(id))
export const useHold = () => useTaskAction(({ id }: { id: string }) => boardService.hold(id))
export const useUndoApprove = () => useTaskAction(({ id }: { id: string }) => boardService.undoApprove(id))
export const useSetDone = () => useTaskAction(({ id, done }: { id: string; done: boolean }) => boardService.setDone(id, done))
export const useSetPriority = () =>
  useTaskAction(({ id, priority }: { id: string; priority: Priority }) => boardService.setPriority(id, priority))
export const useSetProject = () =>
  useTaskAction(({ id, projectId }: { id: string; projectId: string | null }) => boardService.setProject(id, projectId))
export const useDuplicate = () => useTaskAction(({ id }: { id: string }) => boardService.duplicate(id))

/** Deletes tasks; the result is what Undo hands to `useRestoreTasks`. */
export function useDeleteTasks() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (ids: string[]) => boardService.deleteTasks(ids),
    onSettled: () => qc.invalidateQueries({ queryKey: boardKeys.board }),
  })
}

export function useRestoreTasks() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (removed: Removed) => boardService.restoreTasks(removed),
    onSettled: () => qc.invalidateQueries({ queryKey: boardKeys.board }),
  })
}

export function useSaveView() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({ name, query }: { name: string; query: string }) => boardService.saveView(name, query),
    onSettled: () => qc.invalidateQueries({ queryKey: boardKeys.board }),
  })
}

export function useDeleteView() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) => boardService.deleteView(id),
    onSettled: () => qc.invalidateQueries({ queryKey: boardKeys.board }),
  })
}
