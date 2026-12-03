// A run's log, live and finished: the same lines under the same numbers, redacted, read only while somebody
// reads, and never from a file outside the run's own folder.
import { fsPort } from "@hardness/testing/adapters/fs";
import { appendFileSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { StageRunRow } from "@hardness/domain/tasks";
import type { LogLine } from "@hardness/domain/ops";
import { until } from "@hardness/testing/sse";
import { LiveRuns, NoLogError, PAGE_LINES, RUN_LOG_FILE, RunLogs, keepRunLog } from "../run-logs.ts";

const RUN = "11111111-1111-4111-8111-111111111111";
const T = (i: number) => `2026-12-01T10:00:${String(i).padStart(2, "0")}.000000000Z`;
const stamped = (...texts: string[]) => texts.map((text, i) => `${T(i)} ${text}\n`).join("");
const secret = ["machine", "value", "z".repeat(12)].join("-");

let state: string;
let status: StageRunRow["status"];
let live: LiveRuns;
let logs: RunLogs;
/** A fake container's output so far, and who reads it. */
let output: string[];
let gone: boolean;
let readers: number;
let opened: number;

const dirOf = (name = RUN) => {
  const dir = join(state, "runs", name);
  mkdirSync(dir, { recursive: true });
  return dir;
};
const texts = (lines: LogLine[]) => lines.map((line) => `${line.n} ${line.text}`);
const follow = async (after: number, signal: AbortSignal, log?: string) => {
  const lines: LogLine[] = [];
  const done = (async () => {
    for await (const line of await logs.follow("t", RUN, { after, signal, ...(log ? { log } : {}) })) lines.push(line);
  })();
  return { lines, done };
};
const never = new AbortController().signal;

beforeEach(() => {
  state = mkdtempSync(join(tmpdir(), "run-logs-"));
  status = "running";
  live = new LiveRuns();
  output = [];
  gone = false;
  readers = 0;
  opened = 0;
  logs = new RunLogs({
    stateDir: state,
    fs: fsPort,
    runsOf: async () => [{ id: RUN, status } as StageRunRow],
    repoOf: async () => "/r/shop",
    live,
    containers: {
      async *read(container, { follow: following, signal }) {
        opened++;
        readers++;
        try {
          if (container !== "hardness-live") return;
          for (let i = 0; !signal.aborted; ) {
            if (i < output.length) yield { at: T(i), text: output[i++]! };
            else if (!following || gone) return;
            else await new Promise((resolve) => setTimeout(resolve, 2));
          }
        } finally {
          readers--;
        }
      },
    },
    machineSecrets: () => ({ JIRA: secret }),
    repoSecrets: async () => ({ DB: "repo-value-1" }),
    pollMs: 5,
  });
});
afterEach(() => rmSync(state, { recursive: true, force: true }));

describe("a run that ended", () => {
  beforeEach(() => {
    status = "passed";
  });

  it("answers its kept lines by number, a page at a time, next null at the end", async () => {
    await keepRunLog(dirOf(), stamped("a", "b", "c"), (text) => text);
    expect(await logs.page("t", RUN)).toEqual({ lines: [{ n: 1, at: T(0), text: "a" }, { n: 2, at: T(1), text: "b" }, { n: 3, at: T(2), text: "c" }], next: null });
    const first = await logs.page("t", RUN, { limit: 2 });
    expect([texts(first.lines), first.next]).toEqual([["1 a", "2 b"], 3]);
    expect(await logs.page("t", RUN, { from: 3 })).toMatchObject({ lines: [{ n: 3 }], next: null });
    expect(await logs.page("t", RUN, { from: 9 })).toEqual({ lines: [], next: null });
    expect(opened).toBe(0);
  });

  it("goes on numbering when the run had several containers", async () => {
    await keepRunLog(dirOf(), stamped("a", "b"), (text) => text);
    await keepRunLog(dirOf(), stamped("c"), (text) => text);
    expect(texts((await logs.page("t", RUN)).lines)).toEqual(["1 a", "2 b", "3 c"]);
  });

  it("reads a log from before lines had a time, and the checks of a host-only stage", async () => {
    writeFileSync(join(dirOf(), "transcript.log"), "old one\nold two");
    expect((await logs.page("t", RUN)).lines).toEqual([{ n: 1, at: null, text: "old one" }, { n: 2, at: null, text: "old two" }]);
    writeFileSync(join(dirOf(), "checks.log"), `lint ok ${secret}\n`);
    expect(texts((await logs.page("t", RUN, { log: "checks" })).lines)).toEqual(["1 lint ok [secret:JIRA]"]);
  });

  it("redacts the machine's and the repository's secrets on the way out, whatever was kept", async () => {
    await keepRunLog(dirOf(), stamped(`a ${secret}`, "b repo-value-1"), (text) => text);
    expect(texts((await logs.page("t", RUN)).lines)).toEqual(["1 a [secret:JIRA]", "2 b [secret:DB]"]);
  });

  it("keeps a line with the run's own secrets already replaced", async () => {
    await keepRunLog(dirOf(), stamped("qa hunter2-hunter2"), (text) => text.replace("hunter2-hunter2", "[secret:QA]"));
    expect(texts((await logs.page("t", RUN)).lines)).toEqual(["1 qa [secret:QA]"]);
  });

  it("refuses a run that kept no log, a run of another task and a log it does not have", async () => {
    await expect(logs.page("t", RUN)).rejects.toThrow(NoLogError);
    await expect(logs.page("t", "22222222-2222-4222-8222-222222222222")).rejects.toThrow(NoLogError);
    await keepRunLog(dirOf(), stamped("a"), (text) => text);
    await expect(logs.page("t", RUN, { log: "nope" })).rejects.toThrow(NoLogError);
    await expect(logs.follow("t", RUN, { log: "nope", signal: never })).rejects.toThrow(NoLogError);
  });

  it("answers at most a page of lines, whatever was asked for", async () => {
    await keepRunLog(dirOf(), Array.from({ length: PAGE_LINES + 5 }, (_, i) => `${T(0)} l${i}\n`).join(""), (text) => text);
    const page = await logs.page("t", RUN, { limit: 1_000_000 });
    expect([page.lines.length, page.next]).toEqual([PAGE_LINES, PAGE_LINES + 1]);
    expect(await logs.page("t", RUN, { from: page.next! })).toMatchObject({ next: null });
  });
});

describe("paths", () => {
  const outside = () => {
    const dir = mkdtempSync(join(tmpdir(), "run-logs-out-"));
    writeFileSync(join(dir, RUN_LOG_FILE), '{"at":null,"text":"stolen"}\n');
    writeFileSync(join(dir, "transcript.log"), "stolen\n");
    return dir;
  };
  beforeEach(() => {
    status = "passed";
  });
  it.each(["../x", "..", "/etc", "plan/../../x", ".", "", "%2e%2e", "plan\u0000"])("never makes a path of the log's name: %j", async (log) => {
    await keepRunLog(dirOf(), stamped("a"), (text) => text);
    await expect(logs.page("t", RUN, { log })).rejects.toThrow(NoLogError);
  });
  it("reads no link: the file, or the run's folder itself", async () => {
    const out = outside();
    symlinkSync(join(out, RUN_LOG_FILE), join(dirOf(), RUN_LOG_FILE));
    await expect(logs.page("t", RUN)).rejects.toThrow(NoLogError);
    rmSync(join(state, "runs", RUN), { recursive: true });
    symlinkSync(out, join(state, "runs", RUN));
    await expect(logs.page("t", RUN)).rejects.toThrow(NoLogError);
    rmSync(join(state, "runs", RUN));
    await keepRunLog(dirOf(), stamped("a"), (text) => text);
    symlinkSync(out, join(state, "runs", `${RUN}-plan`));
    expect((await logs.list("t", RUN)).map((l) => l.log)).toEqual(["main"]);
    rmSync(out, { recursive: true });
  });
});

describe("a run that runs", () => {
  it("is followed from its container and goes on in the file under the same numbers, each line once", async () => {
    const entry = live.start(dirOf(), { container: "hardness-live", redact: (text) => text });
    output = ["a", "b"];
    const { lines, done } = await follow(0, never);
    await until(() => lines.length === 2, "two lines");
    output.push("c");
    await until(() => lines.length === 3, "the third");
    // The container ends: its lines are in the file before the run's row says so; the last one was never seen live.
    entry.keeping();
    gone = true;
    await keepRunLog(dirOf(), stamped("a", "b", "c", "d"), (text) => text);
    entry.end();
    await until(() => lines.length === 4, "the last line");
    status = "passed";
    await done;
    expect(texts(lines)).toEqual(["1 a", "2 b", "3 c", "4 d"]);
    expect(readers).toBe(0);
  });

  it("resumes after a number, live and kept, with no line lost or twice", async () => {
    const entry = live.start(dirOf(), { container: "hardness-live", redact: (text) => text });
    output = ["a", "b", "c"];
    const stop = new AbortController();
    const one = await follow(2, stop.signal);
    await until(() => one.lines.length === 1, "the line after 2");
    expect(texts(one.lines)).toEqual(["3 c"]);
    stop.abort();
    await one.done;
    await keepRunLog(dirOf(), stamped("a", "b", "c", "d"), (text) => text);
    entry.end();
    status = "passed";
    expect(texts((await logs.page("t", RUN, { from: 4 })).lines)).toEqual(["4 d"]);
  });

  it("pages what it wrote so far, next where to read on, and follows nobody after", async () => {
    live.start(dirOf(), { container: "hardness-live", redact: (text) => text });
    output = ["a", "b", "c"];
    expect(await logs.page("t", RUN, { limit: 2 })).toMatchObject({ lines: [{ n: 1 }, { n: 2 }], next: 3 });
    expect(await logs.page("t", RUN, { from: 3 })).toMatchObject({ lines: [{ n: 3 }], next: 4 });
    expect(await logs.page("t", RUN, { from: 4 })).toEqual({ lines: [], next: 4 });
    expect(readers).toBe(0);
  });

  it("cleans a live line of the run's own secrets too", async () => {
    live.start(dirOf(), { container: "hardness-live", redact: (text) => text.replaceAll("hunter2-hunter2", "[secret:QA]") });
    output = [`hunter2-hunter2 ${secret} repo-value-1`];
    expect(texts((await logs.page("t", RUN)).lines)).toEqual(["1 [secret:QA] [secret:JIRA] [secret:DB]"]);
  });

  it("is not followed when this machine does not wait on its container, and waits with nothing to follow", async () => {
    dirOf();
    const stop = new AbortController();
    const { lines, done } = await follow(0, stop.signal);
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect([lines, opened]).toEqual([[], 0]);
    live.start(dirOf(), { container: "hardness-live", redact: (text) => text });
    output = ["a"];
    await until(() => lines.length === 1, "the line of the container that started");
    stop.abort();
    await done;
  });

  it("is followed only while somebody reads: an abandoned read ends its reader", async () => {
    live.start(dirOf(), { container: "hardness-live", redact: (text) => text });
    output = ["a"];
    const stop = new AbortController();
    const { lines, done } = await follow(0, stop.signal);
    await until(() => lines.length === 1 && readers === 1, "a reader");
    stop.abort();
    await done;
    expect(readers).toBe(0);
    // A reader that just stops asking ends it too.
    for await (const line of await logs.follow("t", RUN, { signal: never })) {
      expect(line.n).toBe(1);
      break;
    }
    expect(readers).toBe(0);
  });

  it("reads a container found again after a restart from its start, after what the run's earlier containers left", async () => {
    await keepRunLog(dirOf(), stamped("first container"), (text) => text);
    live.start(dirOf(), { container: "hardness-live", redact: (text) => text });
    output = ["from its start"];
    expect(texts((await logs.page("t", RUN)).lines)).toEqual(["1 first container", "2 from its start"]);
  });

  it("never reads the same lines from the file and from a container docker has not removed yet", async () => {
    const entry = live.start(dirOf(), { container: "hardness-live", redact: (text) => text });
    output = ["a", "b"];
    entry.keeping();
    await keepRunLog(dirOf(), stamped("a", "b"), (text) => text);
    expect(await logs.page("t", RUN)).toMatchObject({ lines: [{ n: 1 }, { n: 2 }], next: 3 });
    expect(opened).toBe(0);
  });

  it("does not count a line of the file that is still being written", async () => {
    await keepRunLog(dirOf(), stamped("a"), (text) => text);
    appendFileSync(join(dirOf(), RUN_LOG_FILE), '{"at":null,"te');
    expect(texts((await logs.page("t", RUN)).lines)).toEqual(["1 a"]);
  });
});

describe("sub-runs", () => {
  it("are listed with what is live, and each has its own log", async () => {
    live.start(dirOf(`${RUN}-plan-2`), { container: "hardness-live", redact: (text) => text });
    output = ["planning"];
    await keepRunLog(dirOf(`${RUN}-council_security-1`), stamped("a"), (text) => text);
    dirOf(`${RUN}-shots`); // a folder with no log is no sub-run
    dirOf("33333333-3333-4333-8333-333333333333-plan");
    writeFileSync(join(dirOf(), "checks.log"), "ok\n");
    expect(await logs.list("t", RUN)).toEqual([{ log: "main", live: false }, { log: "checks", live: false }, { log: "council_security-1", live: false }, { log: "plan-2", live: true }]);
    expect(texts((await logs.page("t", RUN, { log: "plan-2" })).lines)).toEqual(["1 planning"]);
    const ended = await logs.page("t", RUN, { log: "council_security-1" });
    expect([texts(ended.lines), ended.next]).toEqual([["1 a"], null]);
  });
});
