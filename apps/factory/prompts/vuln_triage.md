# Vuln triage: turn one security alert into a ticket

Turn the security alert below into a ticket for the board: the policy's deadline, a title, a goal and criteria.

## Inputs

### Repository and today
{{context.vulns.repo}}, {{context.vulns.today}}

### The alert
An alert of Dependabot has a package, its ecosystem, the manifest, the vulnerable range, the patched version and the advisory. An alert of code scanning has a rule, a tool and a path. Each alert has its severity and the date when it was created.
{{context.vulns.alert}}

### The vulnerability policy of the company
A page from the wiki, or `(none)` when the wiki has none.
{{context.vulns.policy}}

## Procedure

1. Read the policy. Find the deadline that it sets for the severity of the alert.
2. Decide whether the fix needs the person, with the method in your role.
3. Write the ticket: the title, the goal and the criteria.
4. Write the reason.

## Rules

- Do not invent a version, a CVE or a deadline that the text does not give.

## Answer

- `deadline`: `YYYY-MM-DD` from the policy, or `null` when the policy gives none.
- `needs_decision`: `true` or `false`.
- `title`: 120 characters or fewer.
- `goal`: 600 characters or fewer.
- `acceptance_criteria`: one to five checkable lines, each 300 characters or fewer.
- `reason`: 300 characters or fewer.
