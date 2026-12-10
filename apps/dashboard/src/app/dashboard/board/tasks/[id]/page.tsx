import type { Metadata } from "next"
import { TaskDetailScreen } from "@/features/board"

type Props = { params: Promise<{ id: string }> }

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  return { title: (await params).id }
}

export default async function Page({ params }: Props) {
  return <TaskDetailScreen taskId={(await params).id} />
}
