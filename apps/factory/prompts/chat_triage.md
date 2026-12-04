# Chat triage: one entry for each {{context.chat.source}} item

Triage each chat item for the person below. Give one entry for each item: what the person must do about it.

## Inputs

### Where the items come from
{{context.chat.source}}

### The person
{{context.chat.me}}

### The person's rules
{{context.chat.rules}}

### Items
Each item has its kind, its flag and its floor, when it has them.
{{context.chat.items}}

## Procedure

1. Read each item and its earlier messages.
2. Set the priority of the item with the levels in your role. Do not set it below the floor of the item.
3. Fill the fields under "Answer".

## Rules

- Give exactly one entry for each item id.
- Copy the id without a change. Do not add an id that the list does not have.

## Answer

`items[]`: one entry for each item, in the order of the list. Each entry has these fields:
{{> triage-fields}}
