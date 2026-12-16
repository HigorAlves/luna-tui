# Features/Integrations/GitHub

GitHub accounts, repository refs, polling and board sync.

## Files

### Live/
- `GitHubActivity.swift` — the hub the Luna machine's pull requests feed: the buddy's lines, Home, the Inbox, scenes, mentions and a session's git context read it

### Logic/
- `GitHub.swift` — + On this Mac alerts
- `GitHubRepoRef.swift` — GitHubHost, GitHubRepoRef: a remote's host and repository, a folder's origin, worktrees too

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/GitHub/              GitHubRepoRef (GitHubHost, GitHubRepoRef: a remote's host and repository, a folder's origin, worktrees too)
                                Mark read; SlackAccount), SlackItem (an item in memory, as the machine sorted it: text, context, triage words, its
                                `SlackMachineFacts`; SlackChannel, SlackAuthor, SlackMessage, SlackTs)
                                stage → status; JiraBranch: a branch and a pull request named from the issue), JiraTicketDraft (what
```
