import type { ProcessPort } from "@hardness/application/shared";

import { exec, execOrThrow } from "./exec.ts";

/** The host's processes, as the port the use cases are given. */
export const processPort: ProcessPort = { exec, execOrThrow };
