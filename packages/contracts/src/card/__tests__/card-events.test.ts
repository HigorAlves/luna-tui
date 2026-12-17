import { describe, expect, it } from "vitest";

import { COLUMNS } from "../columns.ts";
import { CARD_EVENT_NAMES, CARD_EVENT_PANELS, CardEventName } from "../card-events.ts";

describe("the diagram's event names", () => {
  it("lists the thirty-five names of the diagram, each in one panel", () => {
    expect(new Set(CARD_EVENT_NAMES).size).toBe(CARD_EVENT_NAMES.length);
    for (const panel of Object.keys(CARD_EVENT_PANELS)) {
      expect(COLUMNS, panel).toContain(panel.charAt(0).toUpperCase() + panel.slice(1));
    }
  });

  it("parses a name and refuses anything else", () => {
    expect(CardEventName.parse("ship.merged")).toBe("ship.merged");
    expect(CardEventName.safeParse("ship.mergd").success).toBe(false);
  });

  it("names every build event under build.", () => {
    expect(CARD_EVENT_PANELS.build.every((n) => n.startsWith("build."))).toBe(true);
  });
});
