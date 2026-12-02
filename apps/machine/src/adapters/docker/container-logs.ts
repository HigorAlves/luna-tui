// A container's output in the order it was written: the two streams in one pipe, as docker keeps them, with
// docker's time on each line. Reading one starts a process; ending the read kills it.
import { spawn } from "node:child_process";

import type { ContainerLogs } from "../../application/run-logs.ts";
import { LineSplitter, parseStamped } from "../../domain/run-log.ts";

/** The arguments of `sh` for a container's log, both streams in one; the name is an argument, never part of the script. */
export const orderedLogsArgs = (container: string, follow = false): string[] => ["-c", 'exec docker logs --timestamps "$@" 2>&1', "sh", ...(follow ? ["--follow"] : []), "--", container];

/** `start` replaces the process in a test. */
export function dockerLogs(start: (args: string[]) => ReturnType<typeof spawn> = (args) => spawn("sh", args, { stdio: ["ignore", "pipe", "ignore"], detached: true })): ContainerLogs {
  return {
    async *read(container, { follow, signal }) {
      if (signal.aborted) return;
      const child = start(orderedLogsArgs(container, follow));
      const kill = () => {
        try {
          process.kill(-child.pid!, "SIGKILL");
        } catch {
          child.kill("SIGKILL");
        }
      };
      const stop = () => {
        kill();
        child.stdout?.destroy();
      };
      signal.addEventListener("abort", stop, { once: true });
      child.on("error", () => child.stdout?.destroy());
      const splitter = new LineSplitter();
      try {
        // One chunk at a time: a reader that stops reading stops docker, and nothing piles up here.
        for await (const chunk of child.stdout!) {
          for (const line of splitter.push(chunk as Buffer)) {
            const parsed = parseStamped(line);
            if (parsed) yield parsed;
          }
          if (signal.aborted) return;
        }
        // What follows the last newline is not a whole line yet; a container that ended has it in its file.
      } catch (error) {
        if (!signal.aborted && (error as NodeJS.ErrnoException).code !== "ERR_STREAM_PREMATURE_CLOSE") throw error;
      } finally {
        signal.removeEventListener("abort", stop);
        if (child.exitCode === null && child.signalCode === null) kill();
      }
    },
  };
}
