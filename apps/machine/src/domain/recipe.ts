// What a pipeline run reads of a recipe (RFC 0015; the fields are the notch's docs/HARNESS.md): its `start` as text, and `model` where it is an engine the
// pack allows. `agent`, `needsPlugin`, `mode`, `reply`, `phases` and `doneWhen` belong to a command-line agent, and no run reads them. Pure.
import { EngineId, PACKS, type PackId, type StageEngines } from "@hardness/contracts";

export interface TicketRecipe {
  name: string;
  start: string;
  model: string | null;
  subtasks: Array<{ text: string; done: boolean }>;
  labels: string[];
  project: { name: string; prefix: string } | null;
  number: number | null;
}

/** The packs a recipe reaches: the plan and the build. */
export const RECIPE_PACKS = ["plan", "plan_fast", "implementing"] as const satisfies readonly PackId[];

const checklist = (items: Array<{ text: string; done: boolean }>): string => items.map((i) => `- [${i.done ? "x" : " "}] ${i.text}`).join("\n");

/** The recipe's first prompt with its placeholders filled from the ticket, each once: the ticket's own text is never read as a placeholder. */
export function recipeText(recipe: TicketRecipe, task: { id: string; title: string; description: string; criteria: readonly string[]; branch: string | null }): string {
  const values: Record<string, string> = {
    "task.title": task.title,
    "task.description": task.description,
    "task.notes": task.description,
    "task.brief": task.description,
    "task.acceptance": checklist(task.criteria.map((text) => ({ text, done: false }))),
    "task.subtasks": checklist(recipe.subtasks),
    "task.labels": recipe.labels.join(", "),
    "task.id": recipe.project && recipe.number !== null ? `${recipe.project.prefix}-${recipe.number}` : task.id.slice(0, 8),
    "task.branch": task.branch ?? "",
    "project.name": recipe.project?.name ?? "",
  };
  return recipe.start.replace(/\{\{\s*([^{}]*?)\s*\}\}/g, (_all, name: string) => values[name] ?? "");
}

/** The engine the recipe names, for each of its packs that allows it. */
export function recipeStages(recipe: Pick<TicketRecipe, "model">): StageEngines {
  const engine = EngineId.safeParse(recipe.model);
  if (!engine.success) return {};
  return Object.fromEntries(RECIPE_PACKS.filter((pack) => PACKS[pack].engines.allowed.includes(engine.data)).map((pack) => [pack, engine.data]));
}
