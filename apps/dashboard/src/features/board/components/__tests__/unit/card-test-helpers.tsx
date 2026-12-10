import { type Mock, vi } from "vitest"
import type { CardActions } from "../../task-card"

/** Every card action as a spy, so a test says which one the click reached. */
export type SpyActions = { [K in keyof CardActions]-?: Mock<NonNullable<CardActions[K]>> }

export function spyActions(): SpyActions {
  return {
    start: vi.fn(),
    approve: vi.fn(),
    hold: vi.fn(),
    looksRight: vi.fn(),
    undoApprove: vi.fn(),
    raise: vi.fn(),
    answer: vi.fn(),
    openSession: vi.fn(),
    openPullRequest: vi.fn(),
    openCard: vi.fn(),
    openFull: vi.fn(),
    setDone: vi.fn(),
    moveTo: vi.fn(),
    setProject: vi.fn(),
    duplicate: vi.fn(),
    remove: vi.fn(),
    saveAsTemplate: vi.fn(),
  } as unknown as SpyActions
}
