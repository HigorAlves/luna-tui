// What waits for a loop of the GitHub area and says so on its own activity while the loop cannot run: a card at `pr_watch` (the PR watch), and a ticket that
// a session holds with an open pull request (its merge closes the ticket). Once per reason, and once more when it is back: nothing waits for a switch that it
// does not name.
import type { TaskRow } from "@hardness/domain/tasks";
import type { Machine } from "./machine.ts";

type Why = "off" | "account";

const SAID = {
  pr_watch: {
    off: "paused: nobody watches this PR while settings/github is off; turn it on, or end the card yourself",
    account: "paused: nobody watches this PR, as there is no GitHub account; add one in the settings",
    back: "the PR watch is on again",
  },
  in_session: {
    off: "the merge can't be seen: settings/github is off; turn it on, or finish the ticket yourself",
    account: "the merge can't be seen: there is no GitHub account; add one in the settings, or finish the ticket yourself",
    back: "the merge can be seen again",
  },
} as const;
type Waiting = keyof typeof SAID;

const waits = (task: Pick<TaskRow, "state" | "session">): Waiting | null =>
  task.state === "pr_watch" ? "pr_watch" : task.state === "in_session" && task.session?.pr && task.session.pr.state !== "merged" ? "in_session" : null;

export function unwatchedNotes(m: Machine): { look(): Promise<void>; stop(): Promise<void> } {
  let stopped = false;
  let tail: Promise<void> = Promise.resolve();
  /** Why the loops cannot run now; null while they do. */
  const why = (): Why | null => (!m.settings.enabled("github") ? "off" : m.live.has("github") ? null : "account");
  const note = async (task: TaskRow): Promise<void> => {
    const stage = waits(task);
    if (!stage) return;
    const { back, ...paused } = SAID[stage];
    const last = (await m.pipeline.events(task.id)).findLast((e) => e.kind === "stage.note" && e.payload.stage === stage)?.payload.note;
    const before = typeof last === "string" && last !== back ? last : null;
    const reason = why();
    const now = reason && paused[reason];
    if (now !== before) await m.pipeline.record(task.id, "stage.note", { stage, note: now ?? back });
  };
  /** One look after another: each sees what the one before it said. */
  const inLine = (work: () => Promise<void>): Promise<void> =>
    (tail = tail
      .then(() => (stopped ? undefined : work()))
      .catch((error: unknown) => console.warn("a ticket could not be told whether its pull request is watched", error)));
  const look = () =>
    inLine(async () => {
      for (const task of await m.pipeline.list()) if (!stopped) await note(task);
    });
  const one = (id: string) => void inLine(async () => note(await m.pipeline.get(id)));
  const off = [
    m.settings.onChange(({ area }) => (area === "github" ? look() : undefined)),
    m.serviceCredentials.onChange(({ kind }) => (kind === "github" ? look() : undefined)),
    m.bus.subscribe((message) => {
      // While the loops run there is nothing to say of a ticket that only begins to wait.
      if (why() === null) return;
      if (message.type === "task.event" && message.event.kind === "transition" && message.event.payload.to === "pr_watch") one(message.event.taskId);
      if (message.type === "task.updated" && message.task.state === "in_session" && message.task.session?.pr) one(message.task.id);
    }),
  ];
  return {
    look,
    stop: async () => {
      stopped = true;
      for (const end of off) end();
      await tail;
    },
  };
}
