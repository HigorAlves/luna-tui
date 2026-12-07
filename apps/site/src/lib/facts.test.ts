import { execFileSync } from "node:child_process"
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { describe, expect, it } from "vitest"
import facts from "@/content/facts.json"
import { collectFacts, diffFacts } from "../../scripts/facts.mjs"

const script = join(__dirname, "../../scripts/facts.mjs")

function fixtureRepo() {
  const root = mkdtempSync(join(tmpdir(), "luna-facts-"))
  for (const dir of ["", "packs", "decisions", "card"]) mkdirSync(join(root, "packages/contracts/src", dir), { recursive: true })
  mkdirSync(join(root, "apps/machine/runner"), { recursive: true })
  mkdirSync(join(root, "apps/machine/runner-qa"), { recursive: true })
  writeFileSync(join(root, "apps/machine/runner/Dockerfile"), "FROM x")
  writeFileSync(join(root, "apps/machine/runner-qa/Dockerfile"), "FROM x")
  writeFileSync(
    join(root, "packages/contracts/src/index.ts"),
    `export const COLUMNS = [\n  "A",\n  "B",\n  "C",\n] as const;\nexport const TaskState = z.enum([\n  "one",\n  "two",\n]);\n`,
  )
  writeFileSync(
    join(root, "packages/contracts/src/packs/packs.ts"),
    `export const PACKS: Record<PackId, Pack> = {\n  triage: {\n    id: "triage",\n  },\n  e2e: {\n    id: "e2e",\n  },\n  evidence: {\n    id: "evidence",\n  },\n  ci_watch: {\n    id: "ci_watch",\n  },\n};\n`,
  )
  return root
}

describe("facts", () => {
  it("counts states, columns, packs and images from the repo files", () => {
    expect(collectFacts(fixtureRepo())).toEqual({ states: 2, columns: 3, packs: 4, images: 2 })
  })

  it("names every drifted field", () => {
    expect(diffFacts({ states: 1, columns: 3 }, { states: 2, columns: 3, packs: 4 })).toEqual(["packs: undefined → 4", "states: 1 → 2"])
  })

  it("lists each decision slot's default engine when the contracts carry the defaults file, and compares it by value", () => {
    const root = fixtureRepo()
    writeFileSync(join(root, "packages/contracts/src/decisions/decision-defaults.json"), JSON.stringify({ risk_score: { default: "jev" }, event_class: { default: "claude:haiku" } }))
    expect(collectFacts(root)).toMatchObject({ packs: 4, decisionDefaults: { event_class: "claude:haiku", risk_score: "jev" } })
    expect(diffFacts({ decisionDefaults: { a: "jev" } }, { decisionDefaults: { a: "jev" } })).toEqual([])
    expect(diffFacts({ decisionDefaults: { a: "jev" } }, { decisionDefaults: { a: "claude:haiku" } })).toEqual(['decisionDefaults: {"a":"jev"} → {"a":"claude:haiku"}'])
  })

  it("committed facts.json has the factory numbers, and a default engine for each of the 36 measured decision slots", () => {
    expect(facts).toMatchObject({ states: 26, columns: 8, packs: 91, images: 3 })
    expect(Object.keys(facts.decisionDefaults)).toHaveLength(36)
  })

  it("--check passes against the real repo", () => {
    expect(() => execFileSync("node", [script, "--check"], { stdio: "pipe" })).not.toThrow()
  })
})
