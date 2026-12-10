import type { Metadata } from "next"
import { Suspense } from "react"
import { BoardScreen } from "@/features/board"

export const metadata: Metadata = { title: "Board" }

export default function Page() {
  return (
    <Suspense>
      <BoardScreen />
    </Suspense>
  )
}
