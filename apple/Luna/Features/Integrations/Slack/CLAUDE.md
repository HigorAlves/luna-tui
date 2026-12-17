# Features/Integrations/Slack

Slack as the Luna machine has it: items, rules, words, inbox.

## Files

### Live/
- `SlackInbox.swift` — what the machine says, in memory: items, groups, the connection, what you do asked of the machine; `isSetUp` is a machine serving Slack; SlackSay: the buddy's lines, held
- `SlackMachine.swift` — the machine's Slack as SlackItem, its state and rules, SlackError, SlackSocketState; pure

### Logic/
- `SlackItem.swift` — an item in memory, as the machine sorted it: text, context, triage words, its `SlackMachineFacts`; SlackChannel, SlackAuthor, SlackMessage, SlackTs
- `SlackItems.swift` — pure: where an item sits (the machine's split), its clock, order, the groups, notices; SlackWords
- `SlackSettings.swift` — the machine's Slack rules as the rows read them, never kept: the account, Read every, quiet hours, Models/GitHub/ GitHubRepoRef (GitHubHost, GitHubRepoRef: a remote's host and repository, a folder's origin, worktrees too) Mark read; SlackAccount

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/Slack/               SlackSettings (the machine's Slack rules as the rows read them, never kept: the account, Read every, quiet hours,
```

```
    Services/Integrations/Slack/ the machine's Slack, none of Luna's own: SlackItems (pure: where an item sits (the machine's split), its clock, order,
                                the groups, notices; SlackWords), SlackInbox (what the machine says, in memory: items, groups, the connection,
                                what you do asked of the machine; `isSetUp` is a machine serving Slack; SlackSay: the buddy's lines, held),
                                SlackMachine (the machine's Slack as SlackItem, its state and rules, SlackError, SlackSocketState; pure)
```
