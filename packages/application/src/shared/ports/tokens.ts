// One typedi token per shared port. The composition root (`apps/machine/src/container.ts`) registers the adapter's object on each; nothing below `apps/machine` reads the container.
import { Token } from "typedi";

import type { CredentialsPort } from "./credentials.ts";
import type { EvidenceStoragePort } from "./evidence-storage.ts";
import type { FreezePort } from "./freeze.ts";
import type { FsPort } from "./fs.ts";
import type { GitPort } from "./git.ts";
import type { ImagePort } from "./image.ts";
import type { ProcessPort } from "./process.ts";
import type { SandboxPort } from "./sandbox.ts";

export const GIT = new Token<GitPort>("git");
export const PROCESS = new Token<ProcessPort>("process");
export const FS = new Token<FsPort>("fs");
export const SANDBOX = new Token<SandboxPort>("sandbox");
export const CREDENTIALS = new Token<CredentialsPort>("credentials");
export const EVIDENCE_STORAGE = new Token<EvidenceStoragePort>("evidence-storage");
export const FREEZE = new Token<FreezePort>("freeze");
export const IMAGE = new Token<ImagePort>("image");
