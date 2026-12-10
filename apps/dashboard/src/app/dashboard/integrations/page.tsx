import type { Metadata } from "next"
import { IntegrationsScreen } from "@/features/integrations"

export const metadata: Metadata = { title: "Integrations" }

export default function Page() {
  return <IntegrationsScreen />
}
