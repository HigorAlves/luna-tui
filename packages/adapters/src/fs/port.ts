import type { FsPort } from "@hardness/application/shared";

import { baseAnswerStore } from "./base-answer-store.ts";
import { copyRegularFile, hashRegularFile, openRegular, readRegularBytes, readRegularFile } from "./bounded.ts";
import { insideRepo } from "./inside-repo.ts";
import { openInside } from "./inside.ts";
import { redactFiles } from "./redact-files.ts";

/** The machine's disk, as the port the use cases are given. */
export const fsPort: FsPort = { baseAnswerStore, copyRegularFile, hashRegularFile, insideRepo, openInside, openRegular, readRegularBytes, readRegularFile, redactFiles };
