// A card at `pr_watch` waits for the PR watch, which is a loop of the GitHub area: while the loop cannot run, the card says so on its activity, and says when
// it is back. No card waits for a switch that it does not name.
import type { Machine } from "./machine.ts";

const STAGE = "pr_watch";
const BACK = "the PR watch is on again";

/** Why nobody watches the PRs now; null while the loop runs. */
function whyPaused(m: Machine): string | null {
  if (!m.settings.enabled("github")) return "paused: nobody watches this PR while settings/github is off; turn it on, or end the card yourself";
  return m.live.has("github") ? null : "paused: nobody watches this PR, as there is no GitHub account; add one in the settings";
}

export function prWatchNotes(m: Machine): { look(): Promise<void>; stop(): Promise<void> } {
  let stopped = false;
  let tail: Promise<void> = Promise.resolve();
  const note = async (id: string): Promise<void> => {
    const events = await m.pipeline.events(id);
    const said = events.findLast((e) => e.kind === "stage.note" && e.payload.stage === STAGE)?.payload.note;
    const before = typeof said === "string" && said !== BACK ? said : null;
    const why = whyPaused(m);
    if (why !== before) await m.pipeline.record(id, "stage.note", { stage: STAGE, note: why ?? BACK });
  };
  /** One look after another: each sees what the one before it said. */
  const look = (): Promise<void> =>
    (tail = tail.then(async () => {
      if (stopped) return;
      for (const { id } of await m.pipeline.watching()) if (!stopped) await note(id);
    }).catch((error: unknown) => console.warn("pr watch: a card could not be told whether its PR is watched", error)));
  const off = [
    m.settings.onChange(({ area }) => (area === "github" ? look() : undefined)),
    m.serviceCredentials.onChange(({ kind }) => (kind === "github" ? look() : undefined)),
    m.bus.subscribe((message) => void (message.type === "task.event" && message.event.kind === "transition" && message.event.payload.to === STAGE && look())),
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
