// A fake GitHub port for tests: every method rejects as "unexpected" unless the test gives
// it an answer, and every call is recorded.
import { vi } from "vitest";

import { type GitHub, GitHubError, type Posted } from "@hardness/application/shared";

type Methods = { [K in keyof GitHub]: GitHub[K] };
/** What a test may give: the method, or (for a post whose id it does not care about) one that answers nothing. */
export type Given = { [K in keyof GitHub]: GitHub[K] extends (...args: infer A) => Promise<Posted> ? (...args: A) => Promise<Posted | void> : GitHub[K] };
const POSTS: ReadonlySet<keyof GitHub> = new Set(["commentOnIssue", "replyToThread"] as const);

export type FakeGitHub = { [K in keyof GitHub]: ReturnType<typeof vi.fn<Methods[K]>> } & {
  /** Every call, as `[method, ...args]`. */
  calls: unknown[][];
};

const METHODS: Array<keyof GitHub> = [
  "viewer",
  "selfLogins",
  "searchMyPrs",
  "listOpenPrs",
  "prFacts",
  "prDiff",
  "prFiles",
  "prComments",
  "prThreads",
  "mergePr",
  "deleteBranch",
  "enqueuePr",
  "fileAtRef",
  "prActivity",
  "prReviews",
  "reviewRule",
  "teamMembers",
  "prMerged",
  "closePr",
  "postReview",
  "replyToThread",
  "resolveThread",
  "threadResolved",
  "threadPr",
  "branchHead",
  "prFilePatch",
  "listReadyIssues",
  "issueAssociation",
  "commentOnIssue",
  "createIssue",
  "defaultBranch",
  "repoPrivate",
  "findPr",
  "searchIssues",
  "openPr",
  "retargetPr",
  "updatePrBranch",
  "codeScanningStale",
  "markPrReady",
  "prChecks",
  "failedRunLog",
  "rerunFailedJobs",
  "updatePrBody",
  "listPrComments",
  "updateComment",
  "prHeadSha",
  "ensureRelease",
  "releaseAssets",
  "updateReleaseBody",
  "latestRelease",
  "recentReleases",
  "dependabotAlerts",
  "codeScanningAlerts",
  "uploadReleaseAsset",
];

export function fakeGitHub(answers: Partial<Given> = {}): FakeGitHub {
  const calls: unknown[][] = [];
  const fake = { calls } as unknown as FakeGitHub;
  for (const method of METHODS) {
    let given = answers[method] as ((...args: unknown[]) => Promise<unknown>) | undefined;
    // One account, whose login the test gives as the viewer's, is the whole set unless the test says otherwise.
    if (method === "selfLogins" && !given && answers.viewer) given = async () => [(await answers.viewer!("")).login];
    (fake as unknown as Record<string, unknown>)[method] = vi.fn(async (...args: unknown[]) => {
      calls.push([method, ...args]);
      if (!given) throw new GitHubError(`unexpected github.${method}(${args.map((a) => JSON.stringify(a)).join(", ")})`);
      const answer = await given(...args);
      return answer === undefined && POSTS.has(method) ? { id: "1", url: "https://github.com/o/a/pull/1#1" } : answer;
    });
  }
  return fake;
}
