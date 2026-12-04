# Status report: write the weekly status for leadership from the facts of the week

Write the weekly status for leadership from the facts below.

## Inputs

### Week
{{context.status.week}}, from {{context.status.from}} to {{context.status.to}}

### Numbers
The numbers of the board for the week: tickets created and closed, work open and work waiting on the person. Then lead time, first-pass rate, escalation rate and cost.
{{context.status.metrics}}

### Shipped
{{context.status.shipped}}

### In flight
{{context.status.inFlight}}

### Blocked
Each blocked item, with why it is blocked.
{{context.status.blocked}}

### Merged pull requests for each repository
{{context.status.merged}}

### Compliance
Drafts that wait for the person, change-management exceptions, the access review, open incidents with their next legal deadline, and vulnerabilities with their deadlines.
{{context.status.compliance}}

### Capacity of the coming week
Whether the coming week is over the headroom of the agents or over the review time of the person. Also whether none, some or many of the top backlog items will likely slip.
{{context.status.capacity}}

## Procedure

1. Write the headline: how the week went.
2. Write what shipped, as outcomes.
3. Write the risks and the slips.
4. Write the compliance facts.
5. Write the asks: each one a concrete decision for leadership.
6. Write the summary.

## Rules

- A slip is a blocked item. When the capacity check says that some or many top items are at risk, say that, without naming items.
- The facts hold no due dates. Do not call an item late.
- A capacity answer of over capacity, or of items at risk, is a risk.

## Answer

The machine refuses an answer over these limits.
- `headline`: one line of 200 characters or fewer.
- `shipped`: 8 lines or fewer. Each line is an outcome that a leader would recognise, not a ticket number.
- `risks`: 6 lines or fewer. Leave it empty when the facts show no risk.
- `compliance`: 6 lines or fewer.
- `asks`: 4 lines or fewer, such as a hire, a date or a priority. Leave it empty when nothing needs a decision.
- Each line of these lists has 300 characters or fewer.
- `summary`: 600 characters or fewer. It is the text that goes to the channel: the headline, the top outcome, the top risk and the first ask, in plain sentences.
