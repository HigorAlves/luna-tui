import { expect, it } from "vitest";

it("never loads the HTTP layer", () => {
  expect(Symbol.for("hardness.openapi.violations") in globalThis).toBe(false);
});
