// The composition root's registry of ports: every shared port (`@hardness/application/shared`) bound to the adapter's object that implements it.
// Explicit factories only, no decorators: `Container.set(TOKEN, object)`. Only the bootstrap reads it, and hands what it reads to the use cases;
// nothing below `apps/machine` imports this file, and tests build their use cases directly.
import { Container } from "typedi";

import { EVIDENCE_STORAGE, FREEZE, FS, GIT, IMAGE, PROCESS, SANDBOX } from "@hardness/application/shared";
import { DOCKER_HOST } from "@hardness/application/ops";
import { DockerHost, sandboxPort } from "@hardness/adapters/docker";
import { evidenceStoragePort } from "@hardness/adapters/evidence-storage";
import { freezePort } from "@hardness/adapters/freeze";
import { fsPort } from "@hardness/adapters/fs";
import { gitPort } from "@hardness/adapters/git";
import { imagePort } from "@hardness/adapters/image";
import { processPort } from "@hardness/adapters/process";

Container.set(GIT, gitPort);
Container.set(PROCESS, processPort);
Container.set(FS, fsPort);
Container.set(SANDBOX, sandboxPort);
Container.set(EVIDENCE_STORAGE, evidenceStoragePort);
Container.set(FREEZE, freezePort);
Container.set(IMAGE, imagePort);
Container.set(DOCKER_HOST, new DockerHost());
// CREDENTIALS has no default here: bootstrap/services.ts binds the gated loader (the engine relay, the runtime kill switch and the monthly caps).
// An ungated default would hand a stage the real Claude token instead of the relay's placeholder, past both gates.

export { Container };
