// The recipe of a ticket (RFC 0015): its own, else its project's. Text and a named engine only; a pipeline run starts no CLI for it.
import type { PlanFields } from "@hardness/contracts";

import type { TicketRecipe } from "@hardness/domain/pipeline";
import type { PlannerStore } from "@application/tickets/planner-store.ts";

export interface RecipeSource {
  of(taskId: string): Promise<TicketRecipe | null>;
}

const text = (value: unknown): string => (typeof value === "string" ? value : "");

export class Recipes implements RecipeSource {
  constructor(
    private readonly planner: Pick<PlannerStore, "get" | "list">,
    private readonly planOf: (taskId: string) => Promise<PlanFields | null>,
    private readonly numberOf: (taskId: string) => Promise<number | null>,
  ) {}

  async of(taskId: string): Promise<TicketRecipe | null> {
    const plan = await this.planOf(taskId);
    if (!plan) return null;
    const project = plan.projectId ? await this.planner.get("project", plan.projectId) : null;
    const id = plan.recipeId ?? (typeof project?.value.recipeId === "string" ? project.value.recipeId : null);
    const recipe = id ? await this.planner.get("recipe", id) : null;
    if (!recipe) return null;
    const [subtasks, labels, number] = await Promise.all([this.planner.list("subtask", taskId), Promise.all(plan.labels.map((label) => this.planner.get("label", label))), this.numberOf(taskId)]);
    return {
      name: text(recipe.value.name),
      start: text(recipe.value.start),
      model: typeof recipe.value.model === "string" ? recipe.value.model : null,
      subtasks: subtasks.rows.map((row) => ({ text: text(row.value.text), done: row.value.done === true })),
      labels: labels.flatMap((label) => (label ? [text(label.value.name)] : [])),
      project: project ? { name: text(project.value.name), prefix: text(project.value.prefix) } : null,
      number,
    };
  }
}
