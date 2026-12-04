# Access review: recommend an action for each flagged access

Recommend an action for each flag of the quarterly access review below: `keep`, `remove`, `reduce` or `investigate`.

## Inputs

### Org and quarter
{{context.access.org}}, {{context.access.period}}

### Flags
One line for each flag: its id, its kind, whether it is new since the last signed review, its subject, its repository and a detail.
- The kind is one of these:
  - `org_owner`: an organization owner.
  - `repo_admin`: a repository admin.
  - `bypass_actor`: a ruleset bypass actor.
  - `admins_not_enforced`: branch protection that does not hold admins.
  - `outside_collaborator`: an outside collaborator.
  - `direct_access`: direct access to a repository.
  - `stale_invitation`: an old invitation that nobody accepted.
  - `dormant`: a dormant member.
- The kind, the repository and the detail are the machine's record.

{{context.access.flags}}

### Removed since the last signed review
The people and accesses that the last signed review had, and that are gone now.
{{context.access.removed}}

## Procedure

1. Read each flag.
2. Choose its action with the method in your role.
3. Write the reason of the action from the facts of the flag.
4. Write the summary.

## Rules

- Do not contradict the machine's record. Do not restate it as your own finding.
- Give one recommendation for each flag. Copy `flagId` without a change. Add no flag that the list does not have.

## Answer

- `recommendations[]`: one `{flagId, action, reason}` for each flag. `reason` has 1 to 300 characters.
- `summary`: 600 characters or fewer. Say what stands out: how many flags are new, and what looks riskiest.
