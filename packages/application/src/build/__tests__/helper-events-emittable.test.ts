import { describe, expect, it } from "vitest";

import { HELPER_EVENT_KINDS } from "@hardness/domain/build";
import { isReservedKind, STAGE_REPORTS } from "@hardness/domain/tasks";
import { EMITTABLE } from "@application/shared/ports.ts";

describe("the ui-designer's rows", () => {
  it("are the machine's own: emittable by a stage runner, reserved against a container, and not a container-reportable name", () => {
    expect(HELPER_EVENT_KINDS).toEqual(["build.helper_started", "build.helper_refused", "build.helper_conflict", "build.helper_picked", "build.helper_ended"]);
    for (const kind of HELPER_EVENT_KINDS) {
      expect((EMITTABLE as readonly string[]).includes(kind), kind).toBe(true);
      expect(isReservedKind(kind), kind).toBe(true);
      expect(STAGE_REPORTS.has(kind), kind).toBe(false);
    }
  });
});
