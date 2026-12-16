# Features/Git

Git, the window's third mode: GitInbox rules, checkouts, store, actions and the views.

## Files

### Live/
- `GitActions.swift` — merge, close, clone, an agent's task: each on the machine; GitMergePolicy, GitAgentJob.header
- `GitDesk.swift` — the keys, questions and writes, by PR
- `GitPullDetails.swift` — the the pull requests are the machine's snapshot; `hasMachine`: with none, Git asks for one
- `GitStore.swift` — the view, the pick, the search and Filter, the list cached per change, what was merged or closed from here; GitDesk (the keys, questions and writes, by PR) + GitPrompts (what each asks), GitPullDetails (the the pull requests are the machine's snapshot; `hasMachine`: with none, Git asks for one), GitActions (merge, close, clone, an agent's task: each on the machine; GitMergePolicy, GitAgentJob.header), picked PR's threads, files and patches; a comment, reply, resolve, re-run
- `MachinePulls.swift` — a session's PR tab, composer, @ and a ticket's branch

### Logic/
- `GitInbox.swift` — the rules, pure: checks, GitHub's merge state, the seven groups and labels (Updated since your review: PRs you reviewed that got new commits, from the machine's all-list), oldest first, counts, the actions with their keys, the machine's blockers, the rows' and cards' words
- `GitPrompts.swift` — what each asks

### Window/
- `GitAccountViews.swift` — whose a PR is, where the machine's accounts mix
- `GitActionMenu.swift` — + GitActionRow
- `GitInspector.swift` — 400 pt; its Checkout card (`GitInbox.checkout`): where the Harness has the repository, Show in Finder and New session here when the Harness is this Mac's, else Clone (asked first, as C)
- `GitListView.swift` — the band, sections, keys; GitNothingCard, GitOfflineCard
- `GitMachineCard.swift`
- `GitPullDetailViews.swift` — threads, files, patch, the comment box
- `GitPullRow.swift` — + GitCheckGlyph, GitAvatar, GitTag, RightClickCatcher
- `GitSheets.swift` — Merge, Close, No checkout on the machine
- `GitSidebar.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Services/Git/               Git, the window's third mode, luna-tui's Pulls, all the Luna machine's: GitInbox (the rules, pure: checks, GitHub's merge state, the six
                                groups and labels, oldest first, counts, the actions with their keys, the machine's blockers, the rows' and cards' words),
                                GitStore (the view, the pick, the search and Filter, the list cached per change, what was merged or closed from here;
                                GitDesk (the keys, questions and writes, by PR) + GitPrompts (what each asks), GitPullDetails (the
                                the pull requests are the machine's snapshot; `hasMachine`: with none, Git asks for one), GitActions (merge, close, clone, an
                                agent's task: each on the machine; GitMergePolicy, GitAgentJob.header),
                                picked PR's threads, files and patches; a comment, reply, resolve, re-run), MachinePulls (a session's PR tab, composer, @ and a ticket's branch)
```

```
    Views/Git/                  Git as the Git study draws it: GitSidebar, GitListView (the band, sections, keys; GitNothingCard,
                                GitOfflineCard), GitPullRow (+ GitCheckGlyph, GitAvatar, GitTag, RightClickCatcher), GitActionMenu (+ GitActionRow),
                                GitInspector (400 pt), GitSheets (Merge, Close, No checkout on the machine),
                                GitAccountViews (whose a PR is, where the machine's accounts mix), GitPullDetailViews (threads, files, patch, the comment box)
```
