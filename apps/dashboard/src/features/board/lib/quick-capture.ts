import type { Priority, QuickCapture } from "../types"

const PRIORITY_BY_DIGIT: Record<string, Priority> = { "0": "none", "1": "urgent", "2": "high", "3": "medium", "4": "low" }

const isoDate = (d: Date) =>
  `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`

/**
 * Reads the New task title's tokens: `#label` (any number), `@project`, `=45m` or `=3h`, `!0`–`!4` and
 * `today` / `tomorrow`. Each token becomes its field and leaves the title; anything that doesn't parse stays
 * in the title as typed. A token must stand alone, so `me@host` is not a project.
 */
export function parseQuickCapture(input: string, now: Date = new Date()): QuickCapture {
  const result: QuickCapture = { title: "", labels: [] }
  const rest: string[] = []

  for (const word of input.trim().split(/\s+/)) {
    let m: RegExpMatchArray | null
    if ((m = word.match(/^#([\w-]+)$/))) result.labels.push(m[1])
    else if ((m = word.match(/^@([\w.-]+)$/))) result.project = m[1]
    else if ((m = word.match(/^=(\d+)(m|h)$/))) result.estimateMinutes = Number(m[1]) * (m[2] === "h" ? 60 : 1)
    else if ((m = word.match(/^!([0-4])$/))) result.priority = PRIORITY_BY_DIGIT[m[1]]
    else if (/^(today|tomorrow)$/i.test(word)) {
      const d = new Date(now)
      if (word.toLowerCase() === "tomorrow") d.setDate(d.getDate() + 1)
      result.planned = isoDate(d)
    } else rest.push(word)
  }

  result.title = rest.join(" ")
  return result
}
