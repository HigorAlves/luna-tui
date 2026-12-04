// What `settings/planner` holds (RFC 0015, frozen by B3), in the shape the settings areas take their values in. `tickets` and `budgets` have no values.
import { PlannerSettings } from "@hardness/contracts";

const stored = (values: Record<string, unknown>): PlannerSettings => {
  const parsed = PlannerSettings.safeParse(values);
  return parsed.success ? parsed.data : PlannerSettings.parse({});
};

/** Only the fields a PATCH names, with no default laid over the others. */
const part = PlannerSettings.partial();

export const plannerValues = {
  read: (values: Record<string, unknown>): Record<string, unknown> => stored(values),
  patch(current: Record<string, unknown>, given: unknown): Record<string, unknown> {
    const named = new Set(Object.keys((given ?? {}) as object));
    const change = Object.fromEntries(Object.entries(part.parse(given)).filter(([field]) => named.has(field)));
    return PlannerSettings.parse({ ...stored(current), ...change });
  },
};

export const plannerSettingsOf = stored;
