// A Pipeline over a test database with the real ports: the Postgres task store (with the stream's change log, when the test gives one), the git port and the sandbox port. A test that does not fake them builds its pipeline here, as `main.ts` builds it from the container.
import { gitPort } from "@hardness/adapters/git";
import { sandboxPort } from "@hardness/adapters/docker";
import { PgTaskStore } from "@hardness/adapters/persistence";
import { Pipeline, type PipelineOptions } from "@hardness/application/pipeline";
import type { StageRunner } from "@hardness/application/shared";
import type { TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";

export class TestPipeline extends Pipeline {
  constructor(db: DataSource, runnerFor: (stage: TaskState) => StageRunner, options: Partial<PipelineOptions> = {}) {
    super(runnerFor, { store: new PgTaskStore(db, options.changes ? { changes: options.changes } : {}), git: gitPort, sandbox: sandboxPort, ...options });
  }
}
