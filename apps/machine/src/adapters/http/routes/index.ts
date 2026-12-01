// The routes of the machine as it was before the areas of RFC 0015, in the order they are mounted.
import type { Hono } from "hono";

import { designRoutes } from "../design.ts";
import { backlogRoutes } from "./backlog.routes.ts";
import { complianceRoutes } from "./compliance.routes.ts";
import { economyRoutes } from "./economy.routes.ts";
import { eventsRoutes } from "./events.routes.ts";
import { githubRoutes } from "./github.routes.ts";
import { jiraRoutes } from "./jira.routes.ts";
import type { RouteDeps } from "./kit.ts";
import { machineRoutes } from "./machine.routes.ts";
import { reposRoutes } from "./repos.routes.ts";
import { slackRoutes } from "./slack.routes.ts";
import { tasksRoutes } from "./tasks.routes.ts";
import { ticketsRoutes } from "./tickets.routes.ts";

// biome-ignore lint/suspicious/noExplicitAny: a router of any schema
export const CORE_ROUTES: ReadonlyArray<(deps: RouteDeps) => Hono<any, any, any>> = [(deps) => designRoutes({ runs: deps.runs, chatRepos: deps.chatRepos, policies: deps.policies, qaImage: deps.qaImage ?? false, resolveRepo: deps.resolveRepo }), machineRoutes, eventsRoutes, reposRoutes, economyRoutes, tasksRoutes, backlogRoutes, complianceRoutes, ticketsRoutes, githubRoutes, slackRoutes, jiraRoutes];
