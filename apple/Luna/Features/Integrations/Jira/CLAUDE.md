# Features/Integrations/Jira

Jira as the Luna machine has it: issue types, links, sync, inbox rules and window views.

## Files

### Live/
- `JiraCommentDigest.swift` — context from the comments on the Import sheet's click: the prompt, the engine, the sheet's state
- `JiraMachine.swift`
- `JiraStore.swift`
- `JiraWindow.swift` — the view, the pick, the search and Filter, a key looked up, held while shown

### Logic/
- `JiraInbox.swift` — the rules, pure: views, sections by status category, counts, due at 23:59 in the account's zone, the ticket's next move, Unlink's state, the criteria
- `JiraIssue.swift` — an issue as the machine read it, never stored; JiraKey
- `JiraLink.swift` — a ticket's one issue, in the ticket's JSON
- `JiraMachineStage.swift` — the machine's task states
- `JiraSettings.swift` — a project's Jira as the machine has it in force: site, project, intake, branch, Import carries
- `JiraSurface.swift` — the window's keys on the registry
- `JiraTicketDraft.swift`

### Window/
- `JiraImportSheet.swift` — Import, as New task draws it from TaskSheetParts: the ticket before it is made, context from the comments, Import or Import and triage
- `JiraInspector.swift` — 400 pt
- `JiraIssueRow.swift` — + JiraInk, JiraTypeTile, JiraLozengeView, JiraTicketChip
- `JiraListView.swift` — the band, sections, keys; JiraNotSetUpCard; "Connect a Harness" with none
- `JiraMachineViews.swift` — the site's tag, what can't be read, Move, a send's facts and failure
- `JiraSheets.swift` — New issue, Comment in Jira
- `JiraSidebar.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Models/Jira/                JiraIssue (an issue as the machine read it, never stored; JiraKey), JiraLink (a ticket's one issue, in the
                                ticket's JSON), JiraSettings (a project's Jira as the machine has it in force: site, project, intake, branch,
                                Import carries), JiraMachineStage (the machine's task states), JiraSurface (the window's keys on the registry)
```

```
    Services/Integrations/Jira/ Jira as the Luna machine has it, nothing of Luna's own: JiraStore (what the machine last said: your issues, each
                                JiraWindow (the view, the pick, the search and Filter, a key looked up, held while shown)
```

```
    Views/Jira/                 JiraMachineViews (the site's tag, what can't be read, Move, a send's facts and failure); Jira as the Jira study draws it: JiraSidebar, JiraListView (the band, sections, keys; JiraNotSetUpCard; "Connect a Harness" with none),
                                JiraIssueRow (+ JiraInk, JiraTypeTile, JiraLozengeView, JiraTicketChip), JiraInspector (400 pt), JiraSheets (New issue, Comment in Jira), JiraImportSheet
                                (Import, as New task draws it from TaskSheetParts: the ticket before it is made, context from the comments,
                                Import or Import and triage)
```
