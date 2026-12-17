# Features/Coordinator

A coordinator and its threads: proposals held for Start N threads, thread tools, the Work list, reports, and their window cards.

## Files

### Logic/
- `CoordinatorTools.swift` — a coordinator's and a thread's tools on Luna's MCP, pure: the lists, a proposal read and refused, a thread's branch and worktree
- `ThreadReports.swift` — a coordinator's threads: a thread's report at its turn's end, the one message reports go in and its cards, the held cards relayed, the role a run's MCP reads
- `WorkItems.swift` — + WorkItem: a coordinator's Work list, W1…, `work_update` merged

### Live/
- `CoordinatorDesk.swift` — ThreadWorktrees, CoordinatorDesk: proposals held for Start N threads, the threads started from that click, thread_send to its own, thread_read, the Work list, thread_report

### Window/
- `CoordinatorPlanCard.swift` — + CoordinatorCards, RelayedCard, ProposalCards (what a session proposes, whole, with its one click; a thread's in its coordinator's chat; BindChip), ThreadReportCard: a coordinator's plan with Start N threads, its threads' held cards relayed, their reports
- `WorkPanel.swift` — a coordinator's Work list in the inspector's place
