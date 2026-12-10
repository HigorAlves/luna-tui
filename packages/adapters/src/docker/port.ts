import type { SandboxPort } from "@hardness/application/shared";

import { appArgs, probeArgs } from "./app.ts";
import { cacheVolumeFor, containerRunning, execInSandbox, hostUser, makeSecretFolder, removeContainer, runSandbox, sandboxExecArgs, serviceHardeningOf } from "./docker.ts";
import { openCardNetwork, openPlainNetwork } from "./egress.ts";
import { readFactoryGuard, readGuardJournal } from "./guard-journal.ts";
import { startServices } from "./services.ts";

/** The docker sandbox, as the port the use cases are given. */
export const sandboxPort: SandboxPort = {
  runSandbox, execInSandbox, startServices, openCardNetwork, openPlainNetwork, readGuardJournal, readGuardCalls: readFactoryGuard, containerRunning, removeContainer, cacheVolumeFor, hostUser, serviceHardeningOf, makeSecretFolder, sandboxExecArgs, appArgs, probeArgs,
};
