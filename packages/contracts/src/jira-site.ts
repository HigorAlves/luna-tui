// A Jira site's address, shared by `settings/jira` and a project's `jira` block. Its own module: stage.ts loads before jira-settings.ts does.
import { z } from "zod";

/** A Jira site's name, or its https address. */
export const JiraSiteAddress = z
  .string()
  .max(255)
  .regex(/^(?:https:\/\/)?[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+(?::\d{1,5})?\/?$/, "a Jira site like acme.atlassian.net")
  .transform((address) => address.toLowerCase().replace(/^https:\/\//, "").replace(/\/$/, ""));

/** The same address as data (no transform: a pack's answer schema becomes JSON Schema); the machine reads it lowercased, without `https://` or a trailing `/`. */
export const JiraSiteText = z.string().max(255).regex(/^(?:https:\/\/)?[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+(?::\d{1,5})?\/?$/, "a Jira site like acme.atlassian.net");

/** A site's address as the machine compares it. */
export const jiraSiteOf = (address: string): string => address.toLowerCase().replace(/^https:\/\//, "").replace(/\/$/, "");
