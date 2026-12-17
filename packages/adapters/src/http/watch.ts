// Announces running stage containers on the event stream, so a client can follow them whether the machine runs on
// the host or in Docker.
import type { Watcher } from "@hardness/application/shared";
import type { Bus } from "./bus.ts";

export class StreamWatcher implements Watcher {
  constructor(private readonly bus: Bus) {}

  async follow(taskId: string, label: string, cwd: string, container: string): Promise<void> {
    this.bus.publish({ type: "stage.started", taskId, label, cwd, container });
  }

  async close(taskId: string): Promise<void> {
    this.bus.publish({ type: "task.closed", id: taskId });
  }
}
