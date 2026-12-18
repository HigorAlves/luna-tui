# Features/Integrations/Machine

The Luna machine (Labs): the connection, its GitHub reads, and the Harness window mode and Settings areas. See docs/notch/MACHINE.md.

## Files

### Live/
- `MachineConnection.swift` — the one connection to the Luna machine while a domain is on: /events, resumed by seq, then each domain's reads once it is ready, backoff, watchdog, sleep heard
- `MachineCredentials.swift` — one desk a kind, its words
- `MachineDomain.swift` — what a domain is
- `MachineDomainStore.swift` — what one is made of
- `MachineDomains.swift` — every domain on the one connection
- `MachineGitHub.swift` — its PRs as GitHubSnapshot, `MachinePullFacts` (with your review and whether the PR changed since), its activity as the buddy's events
- `MachineGitHubDomain.swift` — GitHub: its lists, PR tasks and their gates
- `JiraPicks.swift` — what a project's Jira tab picks from: the sites, each repo's Jira, the site's projects, the project's statuses
- `MachineInboxDomain.swift`
- `MachineJiraDomain.swift`
- `MachineLifecycle.swift` — Start, Stop, Update by luna's Makefile, direct build
- `MachineOpsDomain.swift` — Harness mode's reads, writes and jobs: only while the mode shows
- `MachinePanes.swift`
- `MachineProcessRunner.swift`
- `MachineRepoPick.swift` — which account a repository goes to on the machine
- `MachineSettings.swift` — what its pane keeps and asks
- `MachineSlackDomain.swift`
- `MachineTicketsDomain.swift`
- `MachineTokens.swift` — the address kept, the token each request sends
- `MachineWindow.swift` — what the mode has open and what its keys do
- `RunLogModel.swift` — a run's live log

### Logic/
- `HarnessUnavailable.swift` — the page a screen of the Harness's becomes when it can't be used, pure: when (the reason) and what it says
- `JiraTabChoices.swift` — the Jira tab's choices, pure: a saved unknown value kept, the JQL a pick fills, "Also used by"
- `MachineGroup.swift`
- `FloorCharts.swift` — pure: the Floor's newer charts and cards: each stage's and gate's median and p90, first pass by stage, why tickets escalated (count and plain text), the range's pills, a ticket's spreads, quality a day, the last runs as points, the repository cards and the quiet ones, a stacked chart's average day
- `ChartHover.swift` — pure: how every chart's hover looks: the UTC day (start, middle), the fixed x and y scales from the data, a day's band, the day, row, point or cell nearest a pointer, the card's place beside the band
- `FloorScoreboard.swift` — pure: the Floor's scoreboard: minutes as a person says them, a size against its target, the stages by time lost, each one's top causes in plain words, the pass-rate band (70%), the helper calls, when the section hides
- `RunningBoard.swift` — pure: the Running view's rows (longest running first, found by title or key), the timeline's bars, the pipeline's steps, spend against the ceiling, elapsed time
- `OpsCharts.swift` — pure: the Floor's tiles (value, change, sparkline), stacked days by repository and engine, the work heatmap, the economy's series, `RepoFilter` and `RepoBoard` (a repository's status, order, counts), `ComplianceFilter` and `ComplianceBoard` (a draft's stage, counts, kinds)
- `MachineView.swift`

### Settings/
- `BudgetsPane.swift`
- `MachineClocks.swift`
- `MachineCredentialsCard.swift` — the machine's credentials of one kind: Test, Replace, Remove; this Mac keeps no copy
- `MachineFormParts.swift`
- `MachineGitHubSettings.swift`
- `MachineGroupPane.swift`
- `MachineGroupPanes.swift`
- `MachineInboxSettings.swift`
- `MachineJiraSettings.swift`
- `MachineLifecycleCard.swift` — its commands and their output, direct build
- `MachineOpsSettings.swift`
- `MachinePane.swift` — Settings → Integrations → Luna machine: whether it answers, its address, token and Test
- `MachineSlackSettings.swift`
- `MachineTicketsPane.swift`
- `MachineWideForm.swift`
- `ProjectSettingsSheet.swift`
- `ProjectTabs.swift`
- `ProjectsPane.swift`
- `StoragePane.swift` — Machine → Storage: what Docker holds, the cleanup's schedule and limits, and Clean up now (a dry run's list first, the real run only from Remove); `StorageWords`, its words

### Window/
- `BacklogView.swift`
- `ComplianceView.swift`
- `DesignReportView.swift`
- `EconomyView.swift`
- `FloorView.swift` — the Floor: tiles, the range's pills, closed and spent a day with their average, quality a day, recent runs, time to a pull request by size, pass rate by stage, where the time is lost (the scoreboard), time in each stage, waits for you, the pool, engines, first pass, a ticket's spreads, why they escalated, the repository cards, when work runs
- `ChartHoverParts.swift` — the one hover for every chart: `dayHover` (band behind the plot, card over it, drawn from the plot's frame), `utcDayAxis`, `hoverRow` and `rowHover` (one region for a whole list); a chart's `startHovered` is for the snapshot suite only
- `FloorScoreboardView.swift` — the Floor's scoreboard parts: `OpsScoreBar` (a bar with a target mark), `OpsSizeTileView`, `OpsPassRateRows`, `OpsLostTime`, `OpsHelperCalls`
- `FloorChartParts.swift` — its newer parts: `OpsRangeBars` (median → p90 rows), `OpsRateBars`, `OpsQualityChart`, `OpsRunScatter`, `OpsPill`, `OpsPillRow`, `OpsSpreadTileView`, `OpsReasonCard`, `OpsRepoCardView`
- `RunningView.swift` — Running: the pool in pills, the timeline (`RunningTimeline`), one `RunningCard` a ticket (stage pill, the pipeline's steps, what it does, Build's slices, the Ship watch, spend), `RunningInspector`
- `HarnessUnavailablePage.swift` — that page (the buddy, a code line, the headline, one action, Settings, the details); `HarnessGate`, the one place a screen of the Harness's decides between itself and the page; `HarnessReach`, what it reads of the connection
- `MachineConnectCard.swift` — Views/Machine: the one "Connect a Harness" state, for the board, Today, the Inbox, Git, Jira, Slack, Harness mode (the page, worded for no Harness yet) and the Machine group's panes (its row)
- `OpsChartParts.swift` — the mode's chart parts: `OpsRangeControl` (one range for the Floor and Economy), `OpsTileView`, `OpsSparkline`, `OpsStackedDays` (hover card, legend), `OpsHeatmap`, `OpsRunStrip`, `OpsFilterChips`, `OpsChartEmpty`; colors are `ChartPalette`'s, `docs/design/machine/machine-page.html` is the study
- `MachineModeView.swift` — the window's Harness mode: sidebar, band, inspector
- `MachineParts.swift`
- `MachineSheets.swift`
- `MachineTicketsView.swift`
- `ReposView.swift`
- `RunLogView.swift` — `RunLogSheet`: any screen may put it up

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Services/Integrations/Machine/ MachineConnection (the one connection to the Luna machine while a domain is on: /events, resumed by seq, then
                                each domain's reads once it is ready, backoff, watchdog, sleep heard) + MachineDomain (what a domain is) +
                                MachineTokens (the address kept, the token each request sends) + MachineSettings (what its pane keeps and asks) +
                                MachineLifecycle (Start, Stop, Update by luna's Makefile, direct build) + MachineGitHubDomain (GitHub: its lists, PR tasks and their gates) + MachineGitHub (its PRs as GitHubSnapshot, `MachinePullFacts`, its
                                activity as the buddy's events) — docs/notch/MACHINE.md; MachineRepoPick (which account a repository goes to on the machine); MachineDomains (every domain on the one connection) +
                                MachineDomainStore (what one is made of) + Machine{Tickets,Inbox,Jira,Slack,Ops}Domain (each read while a machine is set up) +
                                MachineOpsDomain (Harness mode's reads, writes and jobs: only while the mode shows) + MachineWindow (what the
                                mode has open and what its keys do) + RunLogModel (a run's live log)
```

```
    Views/Machine/              MachineModeView (the window's Harness mode: sidebar, band, inspector) + MachineParts + one
                                file a view (Floor, Backlog, MachineTickets, Compliance, Economy, Repos, DesignReport) + MachineSheets +
                                RunLogView (`RunLogSheet`: any screen may put it up)
                                send's key, its words), JiraCommentDigest (context from the comments on the Import sheet's click: the prompt,
                                the engine, the sheet's state); the window's fourth mode: JiraInbox (the rules, pure: views, sections by status
                                category, counts, due at 23:59 in the account's zone, the ticket's next move, Unlink's state, the criteria),
                                site, each project's Jira; JiraWords), JiraMachine (what the machine's Jira is asked, its sites and reads, a
```

## More from the old map

- `MachineGroup` — Settings' panes that need the Harness (its group, GitHub, Jira, Slack): shown while it is connected or first connecting (off meanwhile); none set up or unreachable, only Settings → Harness (pure)
- `MachinePanes` — the Machine group's desks on the connection's client, and MachineSettingsDomain: the stream's project, settings and budget changes for them
- `MachineGroupPane` — a Harness pane: away strip and off while first connecting; On this Mac sections stay on
- `MachineGroupPanes` — Integrations → GitHub (+ its review bots, `settings/github`, saved from Save; + On this Mac alerts), Jira, Slack (+ Watches), Inbox
- `MachineFormParts` — the group's form parts: a field kept on Return, a number with its unit and default, tokens, issues by path, the Save bar
- `MachineWideForm` — Integrations → Machine's settings/machine form and the read-only list that needs a restart
- `MachineClocks` — the machine's SLA durations in the Clocks look
- `BudgetsPane` — Machine → Budgets: today's limit and each project's month
- `MachineTicketsPane` — Machine → Tickets & Planner: the board settings screen over the machine's board (time zone, clocks, budgets)
- `ProjectsPane` — Machine → Projects: the list, each project's switch (`active` on the Harness, `PATCH /projects/{id}` on its rev, only from its click; off, the Harness starts no new work there), Add (`ProjectAddSheet`: the repositories on this Mac as Sessions' Open project lists them, each by its GitHub remote, the projects marked, or one typed by its link; linked or cloned on the Harness)
- `ProjectSettingsSheet` — a project's modal: nine tabs, Save as a merge patch, Import and Reset on y
- `ProjectTabs` — each tab over luna.yaml's keys, with the machine's defaults; secrets write-only; Prove checks; session choices
