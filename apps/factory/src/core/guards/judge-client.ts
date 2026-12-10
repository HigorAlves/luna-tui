// The factory's side of the guard's judge (RFC 0012), on the pattern of the run slots (core/economy/slot-mailbox.ts): a request file in
// /out/checks, a wait for the machine's answer, a timeout. The answer is read ONLY from the read-only folder the machine mounts
// (`StageGuard.answers`): /out is writable by the container, so an answer found there could be forged by the agent. A missing folder,
// a bad file and silence are all a timeout, and the caller decides what a timeout means. The client never throws.
//
// It also writes the block notice (`guard-block-<nonce>-<n>.json`): the factory writes it BEFORE it ends an untrusted run, so the machine
// stops the container whatever the container does next. The notice is a claim from the container, so it can only make the outcome stricter.
import { GUARD_MAILBOX, type GuardFinding, GuardAnswer, GuardRequest, guardRequestCanon } from "@hardness/contracts";
import { createHash, randomBytes, randomInt } from "node:crypto";
import { mkdirSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";

/** The longest a call waits for the judge: the machine's own timeout (25 s), its watch beat and a margin. */
export const GUARD_JUDGE_WAIT_MS = 40_000;
const ARGS_MAX = 8000;
const FINDINGS_MAX = 10;

export type JudgeReply = { verdict: "allow" | "block"; reason: string };

export interface GuardJudgeClient {
  /** Asks the machine's judge about one call. Resolves to its answer, or `"timeout"` for silence, a bad file, no answers folder or an abort. */
  ask(request: Omit<GuardRequest, "nonce" | "n">, signal?: AbortSignal): Promise<JudgeReply | "timeout">;
  /** Writes the block notice. Returns whether the file was written. */
  block(notice: { tool: string; findings: GuardFinding[]; reason: string }): boolean;
}

/** The client over the run's checks folder, or null when the run has none (a dry run, a test). */
export function guardJudgeClient(o: { checksDir: string | undefined; answersDir: string | undefined; waitMs?: number; pollMs?: number }): GuardJudgeClient | null {
  if (!o.checksDir) return null;
  const dir = o.checksDir;
  const answers = o.answersDir;
  const waitMs = o.waitMs ?? GUARD_JUDGE_WAIT_MS;
  const pollMs = o.pollMs ?? 100;
  const nonce = randomBytes(4).toString("hex");
  let blocks = 0;

  // A file of an earlier run in a reused folder is never read as this run's.
  try {
    for (const name of readdirSync(dir)) if (/^guard-/.test(name)) rmSync(join(dir, name), { force: true });
  } catch {
    // No folder yet, or not readable: nothing to clear.
  }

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

  /** The machine's answer to request `n`, or null while there is none, when the file is not an answer, or when it names another request body. */
  const answerOf = (n: number, hash: string): JudgeReply | null => {
    if (!answers) return null;
    try {
      const body = GuardAnswer.safeParse(JSON.parse(readFileSync(join(answers, `${GUARD_MAILBOX.answer}-${nonce}-${n}.json`), "utf8")));
      // The agent can write requests too. An answer counts only for the exact body this client wrote.
      return body.success && body.data.requestHash === hash ? { verdict: body.data.verdict, reason: body.data.reason } : null;
    } catch {
      return null;
    }
  };

  return {
    async ask(request, signal) {
      try {
        if (!answers || signal?.aborted) return "timeout";
        // A random id: the agent cannot write the next request ahead of time.
        const n = randomInt(1, 1_000_000_000);
        const body = GuardRequest.parse({ nonce, n, tool: request.tool.slice(0, 64), args: request.args.slice(0, ARGS_MAX), findings: request.findings.slice(0, FINDINGS_MAX) });
        const hash = createHash("sha256").update(guardRequestCanon(body)).digest("hex");
        if (!write(`${GUARD_MAILBOX.request}-${nonce}-${n}.json`, body)) return "timeout";
        const until = Date.now() + waitMs;
        for (;;) {
          const answer = answerOf(n, hash);
          if (answer) return answer;
          if (signal?.aborted || Date.now() >= until) return "timeout";
          await new Promise<void>((resolve) => {
            const timer = setTimeout(resolve, pollMs);
            signal?.addEventListener("abort", () => (clearTimeout(timer), resolve()), { once: true });
          });
        }
      } catch {
        return "timeout";
      }
    },
    block(notice) {
      blocks += 1;
      return write(`${GUARD_MAILBOX.block}-${nonce}-${blocks}.json`, { nonce, n: blocks, tool: notice.tool.slice(0, 64), findings: notice.findings.slice(0, FINDINGS_MAX), reason: notice.reason.slice(0, 300) });
    },
  };
}
