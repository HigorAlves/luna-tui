# Vuln triage: turn one security alert into a ticket

Turn the security alert below into a ticket for the board: a lane, a deadline, a title, a goal and criteria.

## Inputs

### Repository and today
{{context.vulns.repo}}, {{context.vulns.today}}

### The default deadline
The deadline for this severity when the policy gives none, counted by the machine from the date when the alert was created.
{{context.vulns.defaultDeadline}}

### The alert
An alert of Dependabot has a package, its ecosystem, the manifest, the vulnerable range, the patched version and the advisory. An alert of code scanning has a rule, a tool and a path. Each alert has its severity and the date when it was created.
{{context.vulns.alert}}

### The vulnerability policy of the company
A page from the wiki, or `(none)` when the wiki has none.
{{context.vulns.policy}}

## Procedure

1. Pick the lane, with the method in your role.
2. Set the deadline, with the method in your role. When the policy gives no deadline for this severity, use the default deadline above.
3. Write the ticket: the title, the goal and the criteria.
4. Write the reason.

## Rules

- Do not invent a version, a CVE or a deadline that the text does not give.

## Answer

- `lane`: `fast`, `full` or `hold`.
- `deadline`: `YYYY-MM-DD`.
- `severity`: `critical`, `high`, `medium` or `low`.
- `title`: 120 characters or fewer.
- `goal`: 600 characters or fewer.
- `acceptance_criteria`: one to five checkable lines, each 300 characters or fewer.
- `reason`: 300 characters or fewer.
