// A test check that passed beside the review answered for the card's code. When the reviewer then committed (test files only: reviewer-edits.ts), the answer
// still holds for everything but those files, so only they need to run. Pure.
import { isTestFile } from "@domain/graph/graph-impact.ts";

import { SUPPORT_DIR } from "./reviewer-edits.ts";

/** A file a test runner runs by itself, named as one: not a helper that only sits in a test folder, and not a snapshot of a test. */
const RUNNABLE = /(?:^|\/)(?:[^/]*[._-](?:test|spec)\.[a-z0-9]+|test_[^/]+\.[a-z0-9]+|[^/]*[a-z0-9]Tests?\.[a-z0-9]+)$/i;

/**
 * The test files the reviewer's commit (`git diff --name-status`) added or changed, relative to the check's folder and only those under it; null when the
 * check must run whole. Whole when the commit does anything but add or change runnable test files: a removed or renamed file, a fixture, a snapshot, a
 * helper or a config can change what the other tests answer. An empty list means no file of the commit is in the check's folder. A repository with services
 * runs whole too: a new test can disturb another through shared state (a database, a queue), which a narrowed run does not see. Services are declared per
 * repository, not per check, so every test check of such a repository is whole.
 */
export function reviewerTestFiles(nameStatus: string, folder?: string, hasServices = false): string[] | null {
  const prefix = folder && folder !== "." ? `${folder.replace(/\/+$/, "")}/` : "";
  const files: string[] = [];
  if (hasServices && nameStatus.trim()) return null;
  for (const line of nameStatus.split("\n")) {
    if (!line.trim()) continue;
    const [status, ...paths] = line.split("\t");
    const path = paths[0];
    if ((status !== "A" && status !== "M") || paths.length !== 1 || !path) return null;
    if (!isTestFile(path) || !RUNNABLE.test(path) || SUPPORT_DIR.test(path)) return null;
    if (path.startsWith(prefix)) files.push(path.slice(prefix.length));
  }
  return files;
}
