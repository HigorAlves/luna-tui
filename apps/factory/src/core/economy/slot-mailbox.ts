// The factory's side of the run slots (RFC 0014): before a shell command that tests, builds or installs, ask the machine for a slot over the
// /out/checks mailbox and wait for the grant; give it back when the call ends, however it ends. Every file carries this client's nonce, so two
// containers of one card (two writers) never read each other's answers, and the machine tells containers apart by name besides.
//
// It never throws and never blocks a run for good: no mailbox, no answer within `waitMs` (a request is then cancelled, so a late grant is given
// back), or an answer that is not a grant, and the command runs as it would without slots. The answer file is the machine's, but /out is writable
// by the container, so it is read as untrusted: only `{ ok: true }` is a grant, and nothing else in it is used.
import { createHash, randomBytes } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";

import { commandOf } from "./guard.ts";
import { slotIntentOf } from "./observe.ts";

/** The longest a command waits for a slot before it runs as today. The wait is neither working time nor the agent's: the machine's own beat is a quarter second. */
export const SLOT_WAIT_MS = 15 * 60_000;
const MEMORY_DEATH = /\bexit (?:code|status)[: ]+137\b|\bKilled\b|\b137\b/;

export interface SlotCall {
  command: string;
  ok: boolean;
  output: string;
}

export interface SlotClient {
  /** Before the shell command `id` runs: resolves when it holds a slot, or when it should run without one. */
  before(id: string, command: string): Promise<void>;
  /** The call `id` ended (success or failure): its slot goes back. A note for the agent when the command died of memory without a slot, else null. */
  after(id: string, call: SlotCall): string | null;
  /** The run ends: every slot still held goes back (an interrupted call never reports its end). */
  close(): void;
}

export function slotClient(o: { checksDir: string | undefined; work: string; waitMs?: number; pollMs?: number }): SlotClient | null {
  if (!o.checksDir) return null;
  const dir = o.checksDir;
  const nonce = randomBytes(4).toString("hex");
  const waitMs = o.waitMs ?? SLOT_WAIT_MS;
  const pollMs = o.pollMs ?? 100;
  let requests = 0;
  let releases = 0;
  const held = new Map<string, number>();
  /** Commands that died of memory without a slot, to ask for one the next time they run (once each). */
  const forced = new Set<string>();
  const retried = new Set<string>();

  const write = (name: string, body: object): boolean => {
    try {
      mkdirSync(dir, { recursive: true });
      const tmp = join(dir, `.${name}.tmp`);
      writeFileSync(tmp, JSON.stringify(body) + "\n");
      renameSync(tmp, join(dir, name));
      return true;
    } catch {
      return false;
    }
  };
  /** `ended`: how the command went, its line as a hash (flags aside): a command that failed and now passes is progress (the machine's build-progress). */
  const give = (request: number, cancel: boolean, ended?: { command: string; ok: boolean }): void => {
    releases += 1;
    const said = ended ? { command: createHash("sha256").update(commandOf({ tool: "bash", target: ended.command })).digest("hex").slice(0, 10), ok: ended.ok } : {};
    write(`slot-release-${nonce}-${releases}.json`, { n: releases, request, ...(cancel ? { cancel: true } : {}), ...said });
  };
  /** The machine's answer to request `n`: true for a grant, false for a refusal it wrote, null while there is none. */
  const answerOf = (n: number): boolean | null => {
    const path = join(dir, `slot-answer-${nonce}-${n}.json`);
    let text: string;
    try {
      text = readFileSync(path, "utf8");
    } catch {
      return null;
    }
    rmSync(path, { force: true });
    try {
      const body: unknown = JSON.parse(text);
      if (body === null || typeof body !== "object") return null;
      const ok = (body as { ok?: unknown }).ok;
      return ok === true ? true : ok === false ? false : null;
    } catch {
      return null;
    }
  };

  return {
    async before(id, command) {
      try {
        const key = command.trim();
        const intent = slotIntentOf(command, { work: o.work }) ?? (forced.delete(key) ? "retry" : undefined);
        if (!intent || held.has(id)) return;
        requests += 1;
        const n = requests;
        if (!write(`slot-request-${nonce}-${n}.json`, { n, intent })) return;
        const until = Date.now() + waitMs;
        for (;;) {
          const answer = answerOf(n);
          if (answer === true) {
            held.set(id, n);
            return;
          }
          // A refusal is the machine's word that this command runs as it would without slots; garbage is waited out like silence.
          if (answer === false) return;
          if (Date.now() >= until) break;
          await new Promise((resolve) => setTimeout(resolve, pollMs));
        }
        give(n, true);
      } catch {
        // The client never stops a command.
      }
    },
    after(id, call) {
      try {
        const n = held.get(id);
        if (n !== undefined) {
          held.delete(id);
          give(n, false, { command: call.command, ok: call.ok });
          return null;
        }
        const key = call.command.trim();
        if (!call.ok && MEMORY_DEATH.test(call.output.slice(-2000)) && !retried.has(key)) {
          retried.add(key);
          forced.add(key);
          return "That command was killed for lack of memory while it held no run slot. Run it again once: it will get a slot, and with it the sandbox's full memory.";
        }
        return null;
      } catch {
        return null;
      }
    },
    close() {
      for (const [id, n] of [...held]) {
        held.delete(id);
        give(n, false);
      }
    },
  };
}
