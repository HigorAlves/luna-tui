import { GithubSettings } from "@hardness/contracts";

const settingsPart = GithubSettings.partial().strict();
const storedSettings = (values: Record<string, unknown>): GithubSettings => GithubSettings.safeParse(values).data ?? GithubSettings.parse({});

/** What `settings/github` holds, as the settings areas take it: a stored value that does not fit is the default, which trusts no bot. */
export const githubValues = {
  read: (values: Record<string, unknown>): Record<string, unknown> => storedSettings(values),
  patch(current: Record<string, unknown>, given: unknown): Record<string, unknown> {
    const named = new Set(Object.keys((given ?? {}) as object));
    const change = Object.fromEntries(Object.entries(settingsPart.parse(given)).filter(([field]) => named.has(field)));
    return GithubSettings.parse({ ...storedSettings(current), ...change });
  },
};

/** The review bots `settings/github` trusts. */
export const trustedBotsOf = (values: Record<string, unknown>): readonly string[] => storedSettings(values).trustedBots;
