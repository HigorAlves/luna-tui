import type { Metadata } from "next"
import { GitScreen } from "@/features/github"

export const metadata: Metadata = { title: "Git" }

export default function Page() {
  return <GitScreen />
}
