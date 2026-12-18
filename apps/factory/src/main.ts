// Runs one pipeline stage inside its container. The stage itself is in run-main.ts, which tests call in-process.
import { runMain } from "./run-main.ts";

const { code, forced } = await runMain(process.env, (text) => void process.stdout.write(text));
// The invalid-input end and the script-only end exit at once; the normal end lets node drain its output.
if (forced) process.exit(code);
else process.exitCode = code;
