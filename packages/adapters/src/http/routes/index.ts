// The routes of the machine as it was before the areas of RFC 0015, in the order they are mounted.
import type { Hono } from "hono";

import { designRoutes } from "../design.ts";
import { backlogRoutes } from "./tickets/backlog.routes.ts";
import { complianceRoutes } from "./compliance/compliance.routes.ts";
import { economyRoutes } from "./economy/economy.routes.ts";
import { eventsRoutes } from "./tasks/events.routes.ts";
import { githubRoutes } from "./github/github.routes.ts";
import { jiraRoutes } from "./jira/jira.routes.ts";
import type { RouteDeps } from "./kit.ts";
import { machineRoutes } from "./ops/machine.routes.ts";
import { reposRoutes } from "./projects/repos.routes.ts";
import { slackRoutes } from "./slack/slack.routes.ts";
import { tasksRoutes } from "./tasks/tasks.routes.ts";
import { ticketsRoutes } from "./tickets/tickets.routes.ts";

// biome-ignore lint/suspicious/noExplicitAny: a router of any schema
export const CORE_ROUTES: ReadonlyArray<(deps: RouteDeps) => Hono<any, any, any>> = [(deps) => designRoutes({ runs: deps.runs, chatRepos: deps.chatRepos, policies: deps.policies, qaImage: deps.qaImage ?? false, resolveRepo: deps.resolveRepo }), machineRoutes, eventsRoutes, reposRoutes, economyRoutes, tasksRoutes, backlogRoutes, complianceRoutes, ticketsRoutes, githubRoutes, slackRoutes, jiraRoutes];
