import type { Metadata } from "next"
import { BoardScreen } from "@/features/board"

export const metadata: Metadata = { title: "Board" }

export default function Page() {
  return <BoardScreen />
}
