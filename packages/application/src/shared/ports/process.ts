// The port to the host's processes: a command run without a shell, answering with its exit code. The adapter is `adapters/process`.

export interface ExecResult {
  code: number;
  stdout: string;
  stderr: string;
}

/** What a caller may ask of `exec`: the environment, the folder, an abort, a time limit, and a cap on the output kept (the tail of each stream). */
export interface ExecOptions {
  env?: NodeJS.ProcessEnv;
  cwd?: string;
  signal?: AbortSignal;
  timeoutMs?: number;
  outputCap?: number;
  maxBytes?: number;
}

export interface ProcessPort {
  /** Runs a command without a shell and resolves with its exit code instead of throwing. `signal` kills it early; `timeoutMs` kills it after that long. */
  exec(command: string, args: string[], options?: ExecOptions): Promise<ExecResult>;
  /** Like `exec`, but throws with stderr when the command fails. */
  execOrThrow(command: string, args: string[], options?: { env?: NodeJS.ProcessEnv; cwd?: string }): Promise<string>;
}
