import type { FreezePort } from "@hardness/application/shared";

import { settingsFreeze } from "./project-settings.ts";

export const freezePort: FreezePort = { settingsFreeze };
