// How the Jira routes answer what went wrong: a stable code, and for a person's eyes Jira's own words. Nothing is logged here.
import type { Context } from "hono";

import { isFenced } from "../../../application/fence.ts";
import { JiraError, JiraFieldsError } from "../../../application/jira.ts";
import { BadCursorError, FieldsRequiredError, JiraOutcomeUnknownError, NoTransitionError, jiraErrorCode } from "../../../application/jira-issues.ts";
import { SendConflictError, SendPendingError } from "../../../application/jira-sends.ts";
import { NoIssueError } from "../../../application/jira-tasks.ts";
import { BadRequest, fail } from "./kit.ts";

/** The answer for a Jira error; null for one that is not Jira's. */
export function jiraFailure(c: Context, error: unknown): Response | null {
  if (isFenced(error)) return fail(c, 409, "credential_changed", "the site's credential changed meanwhile and nothing was sent: ask again");
  if (error instanceof SendConflictError) return fail(c, 409, "idempotency_conflict", error.message);
  if (error instanceof SendPendingError) return fail(c, 409, "idempotency_pending", error.message);
  if (error instanceof NoTransitionError) return fail(c, 409, "no_transition", error.message);
  if (error instanceof FieldsRequiredError) return fail(c, 422, "fields_required", error.message, { fields: error.fields });
  if (error instanceof JiraFieldsError) return fail(c, 422, "jira_refused", error.message, { fields: error.fields });
  if (error instanceof BadCursorError) throw new BadRequest(error.message);
  if (error instanceof NoIssueError) return fail(c, 404, "no_issue", error.message);
  if (!(error instanceof JiraError)) return null;
  const code = jiraErrorCode(error);
  switch (code) {
    case "no_token":
    case "site_required":
      return fail(c, 409, code, error.message);
    case "no_issue":
    case "unknown_site":
      return fail(c, 404, code, error.message);
    case "jira_rate_limited":
      return fail(c, 429, code, error.message);
    default:
      // A 400 is Jira's refusal of what was asked; anything else is Jira, not the request.
      return error.status === 400 ? fail(c, 422, "jira_refused", error.message) : fail(c, 502, code, error.message);
  }
}

/** Whether an error says that nothing was sent: Jira refused the call, or the machine did before it. Any other leaves the outcome unknown. */
export function jiraRefused(error: unknown): boolean {
  if (error instanceof JiraOutcomeUnknownError) return false;
  return isFenced(error) || error instanceof JiraError || error instanceof NoTransitionError || error instanceof FieldsRequiredError || error instanceof NoIssueError;
}

/** For a router's `onError`: a Jira error's answer, anything else for the app's own. */
export function onJiraError(error: Error, c: Context): Response {
  const answer = jiraFailure(c, error);
  if (answer) return answer;
  throw error;
}

