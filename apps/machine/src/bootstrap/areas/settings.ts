// Settings, credentials and capabilities.
import { capabilitiesRoutes, settingsErrors, settingsRoutes } from "@hardness/adapters/http";
import { createOpenApiRouter } from "@hardness/adapters/http";
import type { AreaFactory } from "./index.ts";

export const settingsArea: AreaFactory = (m) => {
  const routes = createOpenApiRouter();
  routes.route("/", capabilitiesRoutes({ version: m.config.version, settings: m.settings, credentials: m.serviceCredentials, areas: () => m.areas }));
  routes.route("/", settingsRoutes({ settings: m.settings, credentials: m.serviceCredentials, tokenConfigured: m.config.apiToken !== null }));
  return { id: "settings", routes, onError: settingsErrors };
};
