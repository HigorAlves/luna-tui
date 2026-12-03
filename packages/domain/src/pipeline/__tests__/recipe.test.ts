import { PACKS } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { RECIPE_PACKS, type TicketRecipe, recipeStages, recipeText } from "../recipe.ts";

const recipe = (over: Partial<TicketRecipe> = {}): TicketRecipe => ({ name: "orc flow", start: "", model: null, subtasks: [], labels: [], project: null, number: null, ...over });
const task = { id: "b933eac0-7593-4564-ac9b-906df1577792", title: "Fix the cart", description: "It is wrong", criteria: ["adds up"], branch: null };

describe("a recipe in a pipeline run", () => {
  it("fills its placeholders from the ticket", () => {
    const start = "/orc:flow {{task.title}}\n{{ task.description }}\n{{task.acceptance}}\n{{task.subtasks}}\n{{task.id}} {{task.labels}} {{project.name}} {{task.branch}}{{comment}}";
    expect(recipeText(recipe({ start, subtasks: [{ text: "a", done: true }, { text: "b", done: false }], labels: ["ui", "bug"], project: { name: "Luna", prefix: "LUNA" }, number: 14 }), task)).toBe(
      "/orc:flow Fix the cart\nIt is wrong\n- [ ] adds up\n- [x] a\n- [ ] b\nLUNA-14 ui, bug Luna ",
    );
    expect(recipeText(recipe({ start: "{{task.id}}" }), task)).toBe("b933eac0");
  });

  it("fills a placeholder once: what the ticket says is never read as one", () => {
    expect(recipeText(recipe({ start: "{{task.title}}" }), { ...task, title: "{{task.description}}" })).toBe("{{task.description}}");
  });

  it("names an engine only where the pack allows it", () => {
    expect(recipeStages(recipe())).toEqual({});
    expect(recipeStages(recipe({ model: "opus" }))).toEqual({});
    for (const pack of RECIPE_PACKS) for (const engine of PACKS[pack].engines.allowed) expect(recipeStages(recipe({ model: engine }))[pack]).toBe(engine);
    for (const [pack, engine] of Object.entries(recipeStages(recipe({ model: PACKS.implementing.engines.default })))) {
      expect(RECIPE_PACKS).toContain(pack);
      expect(PACKS[pack as keyof typeof PACKS].engines.allowed).toContain(engine);
    }
  });
});
