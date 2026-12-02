// A Jira site's address, shared by `settings/jira` and a project's `jira` block. Its own module: stage.ts loads before jira-settings.ts does.
import { z } from "zod";

/** A Jira site's name, or its https address. */
export const JiraSiteAddress = z
  .string()
  .max(255)
  .regex(/^(?:https:\/\/)?[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+(?::\d{1,5})?\/?$/, "a Jira site like acme.atlassian.net")
  .transform((address) => address.toLowerCase().replace(/^https:\/\//, "").replace(/\/$/, ""));
