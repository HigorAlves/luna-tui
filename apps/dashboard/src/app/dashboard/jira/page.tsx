import type { Metadata } from "next"
import { JiraScreen } from "@/features/jira"

export const metadata: Metadata = { title: "Jira" }

export default function Page() {
  return <JiraScreen />
}
