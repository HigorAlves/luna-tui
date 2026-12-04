# Slack triage: one entry for each inbox item

Triage each Slack item for the person below. Give one entry for each item: what the person must do about it.

## Inputs

### The person
{{context.slack.me}}

### Watches
An item that matches a watch is addressed to the person.
{{context.slack.watches}}

### The person's rules
{{context.slack.rules}}

### Items
{{context.slack.items}}

## Procedure

1. Read each item and its earlier messages.
2. Set the priority of the item with the levels in your role.
3. Fill the fields under "Answer".

## Rules

- Give exactly one entry for each item id.
- Copy the id without a change. Do not add an id that the list does not have.

## Answer

`items[]`: one entry for each item, in the order of the list. Each entry has these fields:
{{> triage-fields}}
