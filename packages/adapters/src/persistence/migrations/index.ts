// Every migration, oldest first. Add each newly generated migration here.
import { Init1792712166445 } from "./1792712166445-Init.ts";
import { AddQueuedColumn1792764472399 } from "./1792764472399-AddQueuedColumn.ts";
import { FactorySeam1792900000000 } from "./1792900000000-FactorySeam.ts";
import { AddQueuedAt1793000000000 } from "./1793000000000-AddQueuedAt.ts";
import { RetireBacklog1793100000000 } from "./1793100000000-RetireBacklog.ts";
import { AddTriad1793200000000 } from "./1793200000000-AddTriad.ts";
import { AddTaskKind1793300000000 } from "./1793300000000-AddTaskKind.ts";
import { RenameKindToRoute1793400000000 } from "./1793400000000-RenameKindToRoute.ts";
import { AddStageRunCases1793500000000 } from "./1793500000000-AddStageRunCases.ts";
import { AddSlackInbox1793600000000 } from "./1793600000000-AddSlackInbox.ts";
import { AddSlackTriageRuns1793700000000 } from "./1793700000000-AddSlackTriageRuns.ts";
import { AddTaskJira1793800000000 } from "./1793800000000-AddTaskJira.ts";
import { AddTaskStateSince1793900000000 } from "./1793900000000-AddTaskStateSince.ts";
import { AddTaskIdempotencyKey1794000000000 } from "./1794000000000-AddTaskIdempotencyKey.ts";
import { AddTaskSeq1794100000000 } from "./1794100000000-AddTaskSeq.ts";
import { AddTaskStages1794200000000 } from "./1794200000000-AddTaskStages.ts";
import { AddRunEngine1794300000000 } from "./1794300000000-AddRunEngine.ts";
import { AddPackRuns1794400000000 } from "./1794400000000-AddPackRuns.ts";
import { AddRunFingerprint1794560000000 } from "./1794560000000-AddRunFingerprint.ts";
import { AddTaskClassification1794570000000 } from "./1794570000000-AddTaskClassification.ts";
import { AddTaskRecordAndEvidence1794580000000 } from "./1794580000000-AddTaskRecordAndEvidence.ts";
import { AddStageRunBaseCommit1794595000000 } from "./1794595000000-AddStageRunBaseCommit.ts";
import { AddTaskArchiveReason1794590000000 } from "./1794590000000-AddTaskArchiveReason.ts";
import { AddTaskCard1794600000000 } from "./1794600000000-AddTaskCard.ts";
import { AddBacklog1794610000000 } from "./1794610000000-AddBacklog.ts";
import { AddTickets1794620000000 } from "./1794620000000-AddTickets.ts";
import { AddTicketCardClaim1794625000000 } from "./1794625000000-AddTicketCardClaim.ts";
import { AddConversations1794700000000 } from "./1794700000000-AddConversations.ts";
import { ReleaseDeletedCards1794800000000 } from "./1794800000000-ReleaseDeletedCards.ts";
import { AddSettings1795100000000 } from "./1795100000000-AddSettings.ts";
import { AddStreamState1795110000000 } from "./1795110000000-AddStreamState.ts";
import { AddStream1795200000000 } from "./1795200000000-AddStream.ts";
import { AddTaskFieldSeq1795210000000 } from "./1795210000000-AddTaskFieldSeq.ts";
import { AddRunNotices1795220000000 } from "./1795220000000-AddRunNotices.ts";
import { AddIdempotencyKeys1795230000000 } from "./1795230000000-AddIdempotencyKeys.ts";
import { AddTaskPlan1795300000000 } from "./1795300000000-AddTaskPlan.ts";
import { AddTaskSession1795310000000 } from "./1795310000000-AddTaskSession.ts";
import { AddPlannerItems1795320000000 } from "./1795320000000-AddPlannerItems.ts";
import { AddBudgets1795330000000 } from "./1795330000000-AddBudgets.ts";
import { EnsureIdempotencyKeys1795340000000 } from "./1795340000000-EnsureIdempotencyKeys.ts";
import { AddGitHubPicks1795400000000 } from "./1795400000000-AddGitHubPicks.ts";
import { AddTicketSite1795500000000 } from "./1795500000000-AddTicketSite.ts";
import { AddSlackWorkspaces1795600000000 } from "./1795600000000-AddSlackWorkspaces.ts";
import { AddSlackLearned1795610000000 } from "./1795610000000-AddSlackLearned.ts";
import { AddSlackItemUndo1795620000000 } from "./1795620000000-AddSlackItemUndo.ts";
import { AddSlackClearedCards1795630000000 } from "./1795630000000-AddSlackClearedCards.ts";
import { AddInbox1795700000000 } from "./1795700000000-AddInbox.ts";
import { AddJobs1795710000000 } from "./1795710000000-AddJobs.ts";
import { AddEditedBySession1795800000000 } from "./1795800000000-AddEditedBySession.ts";
import { AddProjectSettings1795900000000 } from "./1795900000000-AddProjectSettings.ts";
import { AddBoardOrder1796100000000 } from "./1796100000000-AddBoardOrder.ts";
import { AddRunEffortTokensError1796200000000 } from "./1796200000000-AddRunEffortTokensError.ts";
import { AddPackRunTaskId1796300000000 } from "./1796300000000-AddPackRunTaskId.ts";
import { DropSlack1796400000000 } from "./1796400000000-DropSlack.ts";

export const MIGRATIONS: Function[] = [
  Init1792712166445,
  AddQueuedColumn1792764472399,
  FactorySeam1792900000000,
  AddQueuedAt1793000000000,
  RetireBacklog1793100000000,
  AddTriad1793200000000,
  AddTaskKind1793300000000,
  RenameKindToRoute1793400000000,
  AddStageRunCases1793500000000,
  AddSlackInbox1793600000000,
  AddSlackTriageRuns1793700000000,
  AddTaskJira1793800000000,
  AddTaskStateSince1793900000000,
  AddTaskIdempotencyKey1794000000000,
  AddTaskSeq1794100000000,
  AddTaskStages1794200000000,
  AddRunEngine1794300000000,
  AddPackRuns1794400000000,
  AddRunFingerprint1794560000000,
  AddTaskClassification1794570000000,
  AddTaskRecordAndEvidence1794580000000,
  AddTaskArchiveReason1794590000000,
  AddStageRunBaseCommit1794595000000,
  AddTaskCard1794600000000,
  AddBacklog1794610000000,
  AddTickets1794620000000,
  AddTicketCardClaim1794625000000,
  AddConversations1794700000000,
  ReleaseDeletedCards1794800000000,
  AddSettings1795100000000,
  AddStreamState1795110000000,
  AddStream1795200000000,
  AddTaskFieldSeq1795210000000,
  AddRunNotices1795220000000,
  AddIdempotencyKeys1795230000000,
  AddTaskPlan1795300000000,
  AddTaskSession1795310000000,
  AddPlannerItems1795320000000,
  AddBudgets1795330000000,
  EnsureIdempotencyKeys1795340000000,
  AddGitHubPicks1795400000000,
  AddTicketSite1795500000000,
  AddSlackWorkspaces1795600000000,
  AddSlackLearned1795610000000,
  AddSlackItemUndo1795620000000,
  AddSlackClearedCards1795630000000,
  AddInbox1795700000000,
  AddJobs1795710000000,
  AddEditedBySession1795800000000,
  AddProjectSettings1795900000000,
  AddBoardOrder1796100000000,
  AddRunEffortTokensError1796200000000,
  AddPackRunTaskId1796300000000,
  DropSlack1796400000000,
];
