// Reading a container's log: the process is a real one, docker is not.
import { spawn } from "node:child_process";
import { describe, expect, it } from "vitest";

import { until } from "@hardness/testing/sse";
import { dockerLogs, orderedLogsArgs } from "../container-logs.ts";

const T = "2026-12-01T10:00:00.000000000Z";
const alive = (pid: number) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};
const started = (script: string) => {
  const pids: number[] = [];
  const logs = dockerLogs(() => {
    const child = spawn("sh", ["-c", script], { stdio: ["ignore", "pipe", "ignore"], detached: true });
    pids.push(child.pid!);
    return child;
  });
  return { logs, pids };
};

describe("dockerLogs", () => {
  it("yields each whole stamped line, not docker's own words, nor what follows the last newline", async () => {
    const { logs } = started(`printf '${T} a\\n'; printf 'Error response from daemon: No such container\\n'; printf '${T} b\\n${T} half'`);
    const lines = [];
    for await (const line of logs.read("c", { follow: false, signal: new AbortController().signal })) lines.push(line.text);
    expect(lines).toEqual(["a", "b"]);
  });

  it("kills the process when the signal ends it, when the reader stops, and never starts one for an ended signal", async () => {
    const { logs, pids } = started(`printf '${T} a\\n'; sleep 60`);
    const stop = new AbortController();
    const reading = (async () => {
      for await (const _ of logs.read("c", { follow: true, signal: stop.signal }));
    })();
    await until(() => pids.length === 1, "the process");
    await new Promise((resolve) => setTimeout(resolve, 50));
    stop.abort();
    await reading;
    await until(() => !alive(pids[0]!), "its end");
    for await (const _ of logs.read("c", { follow: true, signal: new AbortController().signal })) break;
    await until(() => !alive(pids[1]!), "the second one's end");
    for await (const _ of logs.read("c", { follow: true, signal: AbortSignal.abort() }));
    expect(pids).toHaveLength(2);
  });

  it("is empty, not an error, when the program is not there", async () => {
    const logs = dockerLogs(() => spawn("/no/such/program", [], { stdio: ["ignore", "pipe", "ignore"] }));
    const lines = [];
    for await (const line of logs.read("c", { follow: true, signal: new AbortController().signal })) lines.push(line);
    expect(lines).toEqual([]);
  });
});

describe("orderedLogsArgs", () => {
  it("puts the container's name in an argument, after the end of the options", () => {
    expect(orderedLogsArgs("hardness-a; rm -rf /", true)).toEqual(["-c", 'exec docker logs --timestamps "$@" 2>&1', "sh", "--follow", "--", "hardness-a; rm -rf /"]);
  });
});
