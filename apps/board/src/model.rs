//! Tickets as the machine describes them (packages/contracts/src/api.ts), how the board shows them,
//! and the markdown they are edited as. No I/O here.

use std::time::{SystemTime, UNIX_EPOCH};

use std::collections::BTreeMap;

use serde::Deserialize;
use serde_json::Value;

/// Board columns: the diagram's seven stages, then Done. Same order as the machine's contracts (`COLUMNS`; a task's column is `COLUMN_OF[state]` there).
pub const COLUMNS: [&str; 8] = [
    "Intake", "Triage", "Plan", "Build", "Verify", "Evidence", "Ship", "Done",
];

#[derive(Deserialize, Clone, Copy, Debug, PartialEq)]
pub struct Diff {
    pub added: u64,
    pub removed: u64,
}

#[derive(Deserialize, Clone, Copy, Debug, PartialEq)]
pub struct Tests {
    pub passed: u64,
    pub total: u64,
}

/// A running stage nobody has heard from for this long reads as stale: a dead `docker logs -f`
/// tab should not look like progress.
pub const STALE_SECS: u64 = 20 * 60;

#[derive(Deserialize, Clone, Debug, Default)]
pub struct Retries {
    pub verify: u32,
    pub e2e: u32,
    pub ci: u32,
    pub total: u32,
    /// Runs taken on a stronger engine after a `too_complex` escalation; absent from older machines.
    #[serde(default)]
    pub stronger: u32,
    /// The next implementing run is that one shot.
    #[serde(default)]
    pub stronger_next: bool,
}

/// Where a task came from, when it was created from an outside issue, a Slack message or a
/// Jira issue. `kind` stays a plain string so kinds this board does not know still load; an
/// issue has `repo`, `number` and `url`, a Slack message `channel`, `ts` and `permalink`, a
/// Jira issue `key`, `url` and `issueType`, a Luna Notch work order `ref`, `id` and `jiraKey`.
#[derive(Deserialize, Clone, Debug)]
pub struct TaskSource {
    pub kind: String,
    #[serde(default)]
    pub repo: Option<String>,
    #[serde(default)]
    pub number: Option<u64>,
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub channel: Option<String>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the board links through the permalink
    pub ts: Option<String>,
    #[serde(default)]
    pub permalink: Option<String>,
    #[serde(default)]
    pub key: Option<String>,
    #[serde(default, rename = "issueType")]
    #[allow(dead_code)] // part of the contract; the link carries the type once synced
    pub issue_type: Option<String>,
    /// A Luna Notch work order's ticket (`LUNA-14`).
    #[serde(default, rename = "ref")]
    pub reference: Option<String>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the board names the work order by its ref
    pub id: Option<String>,
    #[serde(default, rename = "jiraKey")]
    pub jira_key: Option<String>,
}

impl TaskSource {
    /// The link to open for the source: the issue's URL (GitHub or Jira) or the Slack permalink.
    pub fn link(&self) -> Option<&str> {
        self.url.as_deref().or(self.permalink.as_deref())
    }

    /// `notch LUNA-14` for a task Luna Notch sent, else None: the card and the popup header wear it.
    pub fn notch_tag(&self) -> Option<String> {
        (self.kind == "notch").then(|| {
            format!("notch {}", self.reference.as_deref().unwrap_or_default())
                .trim_end()
                .to_string()
        })
    }

    /// `GitHub     acme/app#42 · url`, `Jira       PLAT-123 · url`, `Luna Notch LUNA-14 · PLAT-9`
    /// or `Slack      #channel · permalink`, for the ticket popup.
    pub fn detail_line(&self) -> String {
        match (self.repo.as_deref(), self.number) {
            (Some(repo), Some(number)) => format!(
                "GitHub     {repo}#{number} · {}",
                self.url.as_deref().unwrap_or("")
            ),
            _ if self.kind == "jira" => format!(
                "Jira       {} · {}",
                self.key.as_deref().unwrap_or("?"),
                self.url.as_deref().unwrap_or("")
            ),
            _ if self.kind == "notch" => {
                let jira = self
                    .jira_key
                    .as_deref()
                    .map(|k| format!(" · {k}"))
                    .unwrap_or_default();
                format!(
                    "Luna Notch {}{jira}",
                    self.reference.as_deref().unwrap_or("?")
                )
            }
            _ => format!(
                "Slack      {} · {}",
                self.channel.as_deref().unwrap_or("?"),
                self.permalink.as_deref().unwrap_or("")
            ),
        }
    }
}

/// The urgency sub-scores of a record, 1 to 3.
#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
pub struct SubScores {
    pub who: f64,
    pub what: f64,
    pub impact: f64,
    pub time: f64,
    pub demand: f64,
}

/// The priority and what it came from.
#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct UrgencyDetail {
    pub priority: String,
    pub sub_scores: SubScores,
}

/// The Triage Record on a card (the machine's `TriageRecord`): what triage understood, composed by the machine.
#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct TriageRecord {
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub goal: String,
    #[serde(default)]
    pub summary: Option<String>,
    #[serde(default)]
    pub type_of_work: Option<String>,
    #[serde(default)]
    pub size: String,
    #[serde(default)]
    pub urgency_detail: Option<UrgencyDetail>,
    #[serde(default)]
    pub risk_prelim: Option<String>,
    /// `machine` or `person`.
    #[serde(default)]
    pub decision_by: Option<String>,
    #[serde(default)]
    pub version: Option<u32>,
    #[serde(default)]
    pub edited_fields: Vec<String>,
}

/// What `E` corrects, in the order its picker lists them: the machine's key, a label and the values it accepts.
pub const RECORD_FIELDS: [(&str, &str, &[&str]); 5] = [
    (
        "kind",
        "kind",
        &["bug", "feature", "task", "chore", "question", "incident"],
    ),
    (
        "typeOfWork",
        "type of work",
        &["frontend", "backend", "infra", "data", "docs", "mixed"],
    ),
    ("size", "size", &["XS", "S", "M", "L", "XL"]),
    ("riskPrelim", "risk", &["low", "medium", "high"]),
    ("priority", "priority", &["P0", "P1", "P2", "P3"]),
];

impl TriageRecord {
    /// The record's value for one of `RECORD_FIELDS` by key.
    pub fn value_of(&self, key: &str) -> Option<&str> {
        match key {
            "kind" => Some(self.kind.as_str()),
            "typeOfWork" => self.type_of_work.as_deref(),
            "size" => Some(self.size.as_str()),
            "riskPrelim" => self.risk_prelim.as_deref(),
            "priority" => self.urgency_detail.as_ref().map(|u| u.priority.as_str()),
            _ => None,
        }
    }
}

fn feature_route() -> String {
    "feature".to_string()
}

/// The card's ceiling in money: `ceiling_usd` is None when nothing limits it (no ceiling, or exempt).
#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct TaskBudget {
    #[serde(default)]
    pub ceiling_usd: Option<f64>,
    #[serde(default)]
    pub exempt: bool,
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Task {
    pub id: String,
    pub title: String,
    pub description: String,
    pub criteria: Vec<String>,
    pub repo_path: Option<String>,
    pub branch: Option<String>,
    pub worktree_path: Option<String>,
    pub state: String,
    pub column: String,
    /// Which graph the task walks: `feature` (a ticket), `setup` (proposes the repo's luna.yaml,
    /// then closes) or a PR task's route. Absent from machines that predate it.
    #[serde(default = "feature_route")]
    pub route: String,
    pub waiting_on_you: bool,
    pub running: bool,
    /// Ready to run, but waiting for a free concurrency slot.
    pub queued: bool,
    pub retries: Retries,
    pub resume_to: Option<String>,
    pub reason: Option<String>,
    /// Why the ticket was archived (`duplicate`, `sla_expired`, `rejected`, `not_for_agent`, `pr_closed`, `no_setup`, `no_answer`, `split`, `cancelled`: a draft a person moved from Intake to Done); absent otherwise and from machines that predate archiving.
    #[serde(default)]
    pub archive_reason: Option<String>,
    /// The Triage Record, once triage wrote one; absent before and from machines that predate it.
    #[serde(default)]
    pub record: Option<TriageRecord>,
    /// The Evidence Pack the machine kept on the task (what `GET /tasks/:id` serialises); absent before Evidence and from machines that predate it.
    #[serde(default)]
    pub evidence: Option<Value>,
    /// What every stage run of this ticket has cost so far; None when unknown.
    #[serde(default)]
    pub spent_usd: Option<f64>,
    /// The ceiling in money in force for the card (the machine's or its own, with what approves granted); absent from machines that predate it.
    #[serde(default)]
    pub budget: Option<TaskBudget>,
    /// Wall time its stage runs took; the branch's diff against its base; verifying's results.
    #[serde(default)]
    pub worked_ms: Option<f64>,
    #[serde(default)]
    pub diff: Option<Diff>,
    #[serde(default)]
    pub tests: Option<Tests>,
    pub created_at: String,
    pub updated_at: String,
    /// Absent on tasks made by hand, and from machines that predate it.
    #[serde(default)]
    pub source: Option<TaskSource>,
    /// The Jira issue the ticket is linked to, as the machine last synced it; None when unlinked.
    #[serde(default)]
    pub jira: Option<JiraLink>,
    /// The ticket's SLA clocks, computed by the machine at snapshot time; None from machines
    /// that predate them.
    #[serde(default)]
    pub sla: Option<TaskSla>,
    /// The task's own engine per pack (`PATCH /tasks/:id/stages`); a pack left out runs on
    /// luna.yaml's, else its default. Empty from machines that predate engines.
    #[serde(default)]
    pub stages: BTreeMap<String, String>,
    /// What the card keeps of where it came from (the machine's `CardFields`): every report of it, who filed it,
    /// who follows it, its project and owners, its attachments (references) and the duplicates merged into it.
    /// All empty from machines that predate them. Every text in them is a stranger's: print through `detail::plain`.
    #[serde(default)]
    pub sources: Vec<Value>,
    #[serde(default)]
    pub reporter: Option<Value>,
    #[serde(default)]
    pub followers: Vec<String>,
    #[serde(default)]
    pub project: Option<String>,
    #[serde(default)]
    pub owners: Vec<String>,
    #[serde(default)]
    pub attachments: Vec<Value>,
    #[serde(default)]
    pub merged: Vec<Value>,
    /// The card (or backlog item) this one was merged into, and the cards linked as related.
    #[serde(default)]
    pub merged_into: Option<String>,
    #[serde(default)]
    pub related: Vec<String>,
    /// A split and a stack (wave 15): the card this one was split from and its place, what it was split into, what it waits for, the parent it is built on.
    #[serde(default)]
    pub split_from: Option<String>,
    #[serde(default)]
    pub split_part: Option<SplitPart>,
    #[serde(default)]
    pub split_into: Vec<String>,
    #[serde(default)]
    pub depends_on: Vec<String>,
    #[serde(default)]
    pub base: Option<StackBase>,
    #[serde(default)]
    pub risk_floor: Option<String>,
    #[serde(default)]
    pub start_when_ready: bool,
}

/// Part `n` of `of` of a split.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct SplitPart {
    pub n: u32,
    pub of: u32,
}

/// The card a stacked card is built on, and its branch.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct StackBase {
    pub card: String,
    pub branch: String,
}

/// The last declared transition Jira refused, until the next one succeeds.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct JiraBlocked {
    pub wanted: String,
    #[serde(default)]
    pub current: Option<String>,
    #[serde(default)]
    pub why: String,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the Activity section carries the time
    pub at: String,
}

impl JiraBlocked {
    /// `no transition to "In Review" from "Blocked"`, with Jira's own words after a dash when
    /// it gave any.
    pub fn line(&self) -> String {
        let head = format!(
            "no transition to \"{}\" from \"{}\"",
            self.wanted,
            self.current.as_deref().unwrap_or("?")
        );
        if self.why.trim().is_empty() {
            head
        } else {
            format!("{head} — {}", self.why.trim())
        }
    }
}

/// The linked issue as the machine last saw it (packages/contracts/src/jira.ts `JiraLink`).
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct JiraLink {
    pub key: String,
    pub url: String,
    #[serde(default)]
    pub issue_type: Option<String>,
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default)]
    pub priority: Option<String>,
    #[serde(default)]
    pub due_at: Option<String>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the board trusts the snapshot's freshness
    pub synced_at: Option<String>,
    #[serde(default)]
    pub blocked: Option<JiraBlocked>,
}

impl JiraLink {
    /// `PLAT-123 · In Progress · due Fri · High`: the parts the issue has, for the Overview.
    pub fn summary(&self, now: u64) -> String {
        let mut parts = vec![self.key.clone()];
        parts.extend(self.status.clone());
        parts.extend(
            self.due_at
                .as_deref()
                .map(|due| format!("due {}", due_day(due, now))),
        );
        parts.extend(self.priority.clone());
        parts.join(" · ")
    }
}

/// One SLA clock (packages/contracts/src/jira.ts `SlaClock`): when it is due, whether it has passed,
/// and what it allows. The gate clock also says `since` when and at which `state`; the stage
/// clock which `stage` and whether it is past 80% (`warn`).
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlaClock {
    pub due_at: String,
    #[serde(default)]
    pub overdue: bool,
    #[serde(default)]
    pub target_secs: u64,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the label counts from due − target
    pub since: Option<String>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the status line already names the gate
    pub state: Option<String>,
    #[serde(default)]
    pub stage: Option<String>,
    #[serde(default)]
    pub warn: bool,
}

/// How a clock reads: inside its target, past 80% of it, or past it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tone {
    Plain,
    Warn,
    Over,
}

impl SlaClock {
    /// Seconds left until the clock is due; negative once it is past.
    pub fn left(&self, now: u64) -> i64 {
        unix_secs(&self.due_at).map_or(0, |due| due as i64 - now as i64)
    }

    /// `12m of 1h` while it runs, `overdue 40m` once it is past (by the flag, or by the clock).
    pub fn label(&self, now: u64) -> String {
        let left = self.left(now);
        if self.overdue || left < 0 {
            format!("overdue {}", age_secs(left.unsigned_abs()))
        } else {
            let elapsed = (self.target_secs as i64 - left).max(0) as u64;
            format!("{} of {}", age_secs(elapsed), age_secs(self.target_secs))
        }
    }

    pub fn tone(&self, now: u64) -> Tone {
        if self.overdue || self.left(now) < 0 {
            Tone::Over
        } else if self.warn {
            Tone::Warn
        } else {
            Tone::Plain
        }
    }
}

/// The ticket's clocks (packages/contracts/src/jira.ts `TaskSla`); each is null while its condition
/// does not hold (no gate open, no stage running, no Jira due date).
#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct TaskSla {
    #[serde(default)]
    pub gate: Option<SlaClock>,
    #[serde(default)]
    pub stage: Option<SlaClock>,
    #[serde(default)]
    pub cycle: Option<SlaClock>,
    #[serde(default)]
    pub jira_due: Option<SlaClock>,
}

impl TaskSla {
    /// The Overview's `SLA` row, one part per clock the ticket has, each with its tone:
    /// `gate 12m of 1h`, `stage implementing 42m of 4h`, `cycle 1d 3h of 3d`, `jira due Fri`.
    pub fn parts(&self, now: u64) -> Vec<(String, Tone)> {
        let mut parts = Vec::new();
        if let Some(gate) = &self.gate {
            parts.push((format!("gate {}", gate.label(now)), gate.tone(now)));
        }
        if let Some(stage) = &self.stage {
            parts.push((
                format!(
                    "stage {} {}",
                    stage.stage.as_deref().unwrap_or("running"),
                    stage.label(now)
                ),
                stage.tone(now),
            ));
        }
        if let Some(cycle) = &self.cycle {
            parts.push((format!("cycle {}", cycle.label(now)), cycle.tone(now)));
        }
        if let Some(due) = &self.jira_due {
            parts.push((
                format!("jira due {}", due_day(&due.due_at, now)),
                due.tone(now),
            ));
        }
        parts
    }

    /// Any clock past its target: the card and the Overview go red.
    pub fn any_overdue(&self) -> bool {
        [&self.gate, &self.stage, &self.cycle, &self.jira_due]
            .into_iter()
            .flatten()
            .any(|c| c.overdue)
    }

    pub fn gate_overdue(&self) -> bool {
        self.gate.as_ref().is_some_and(|g| g.overdue)
    }

    pub fn stage_overdue(&self) -> bool {
        self.stage.as_ref().is_some_and(|s| s.overdue)
    }

    /// The running stage is past 80% of its target but not over it: the card's age turns yellow.
    pub fn stage_warn(&self) -> bool {
        self.stage.as_ref().is_some_and(|s| s.warn && !s.overdue)
    }
}

/// `today`, `tomorrow`, the weekday inside a week, else `MM-DD`: how a due date reads.
pub fn due_day(iso: &str, now: u64) -> String {
    let Some(due) = unix_secs(iso) else {
        return iso.chars().take(10).collect();
    };
    let (due_day, today) = ((due / 86_400) as i64, (now / 86_400) as i64);
    const DAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
    match due_day - today {
        0 => "today".to_string(),
        1 => "tomorrow".to_string(),
        2..=6 => DAYS[((due_day + 4).rem_euclid(7)) as usize].to_string(),
        _ => iso.get(5..10).unwrap_or(iso).to_string(),
    }
}

/// `GET /jira/search?q=`: one issue the query matched.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct JiraIssueHit {
    pub key: String,
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the picker row keeps to key, status, summary
    pub issue_type: Option<String>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; linking goes by key
    pub url: String,
}

/// `GET /jira/status`: whether Jira is configured and reachable.
#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct JiraStatus {
    pub configured: bool,
    #[serde(default)]
    pub site: Option<String>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the machine raises the expiry warning
    pub token_expires_at: Option<String>,
    #[serde(default)]
    pub error: Option<String>,
}

/// Verifying's verdict on one of test_design's cases, by title.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct CaseResult {
    pub title: String,
    pub ok: bool,
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct StageRun {
    #[serde(default)]
    pub id: Option<String>,
    pub stage: String,
    pub attempt: u32,
    pub status: String,
    /// What the run cost and how many model turns it took; null while it runs or for a stub.
    #[serde(default)]
    pub cost_usd: Option<f64>,
    #[serde(default)]
    pub turns: Option<u32>,
    /// When it started and ended; absent from machines that predate them.
    #[serde(default)]
    pub started_at: Option<String>,
    #[serde(default)]
    pub ended_at: Option<String>,
    /// Verifying's per-case verdicts, when the run could tell them apart.
    #[serde(default, deserialize_with = "null_as_empty")]
    pub cases: Vec<CaseResult>,
    /// The engine the run started on (`codex:sol`); None for a host-only stage or an older run.
    #[serde(default)]
    pub engine: Option<String>,
}

/// The machine sends `"cases": null` for a run with no verdicts; that is an empty list, not
/// an error that blanks the whole ticket.
fn null_as_empty<'de, D, T>(deserializer: D) -> Result<Vec<T>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de>,
{
    Ok(Option::<Vec<T>>::deserialize(deserializer)?.unwrap_or_default())
}

impl StageRun {
    /// How long the run took (`3m`), or has been running so far; None without a start time.
    pub fn took(&self, now: u64) -> Option<String> {
        let start = unix_secs(self.started_at.as_deref()?)?;
        let end = self.ended_at.as_deref().and_then(unix_secs).unwrap_or(now);
        Some(fmt_ms(Some(end.saturating_sub(start) as f64 * 1000.0)))
    }
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Approval {
    /// The machine's id for this ask: a withdrawn gate asked again is a different approval.
    #[serde(default)]
    pub id: Option<String>,
    /// The gate this is (`awaiting_approval`, `awaiting_test_check`, ...); absent from machines
    /// that predate it, in which case `kind_or_guess` reads it off the request's shape.
    #[serde(default)]
    pub kind: Option<String>,
    pub requested: Value,
    pub decision: Option<String>,
    #[serde(default)]
    pub reason: Option<String>,
    #[serde(default)]
    pub decided_at: Option<String>,
    /// What came with the decision: who approved (`approver`, and `approvers` once two did).
    #[serde(default)]
    pub response: Option<Value>,
}

/// A score as the board prints it: `2`, `1.5`.
fn score_text(v: &Value) -> Option<String> {
    let n = v.as_f64()?;
    Some(if n.fract() == 0.0 {
        format!("{n:.0}")
    } else {
        format!("{n:.1}")
    })
}

impl Approval {
    /// What triage chose at a gate that waits on its own (`conversation`, `archive`); None at the plan's.
    pub fn outcome(&self) -> Option<&str> {
        self.requested["outcome"].as_str()
    }

    /// `plan`, `fast lane` (with why it moved lanes), `conversation`, `archive (duplicate)`; None on a plan from before the lanes.
    pub fn outcome_line(&self) -> Option<String> {
        let r = &self.requested;
        match self.outcome() {
            Some("archive") => Some(match self.archive_reason() {
                Some(reason) => format!("archive ({reason})"),
                None => "archive".to_string(),
            }),
            Some(other) => Some(other.replace('_', " ")),
            None => {
                let lane = match r["lane"].as_str() {
                    Some("fast") => "fast lane",
                    Some(_) => "plan",
                    None if r["risk"].is_object() => "plan",
                    None => return None,
                };
                Some(match r["laneNote"].as_str().filter(|n| !n.is_empty()) {
                    Some(note) => format!("{lane} · {note}"),
                    None => lane.to_string(),
                })
            }
        }
    }

    /// `high (blast 2 · reversibility 1.5 · data 0)`: the plan's risk and the three scores behind it.
    pub fn risk_line(&self) -> Option<String> {
        let risk = &self.requested["risk"];
        let level = risk["level"].as_str()?;
        let scores: Vec<String> = [
            ("blast", "blast_radius"),
            ("reversibility", "reversibility"),
            ("data", "data_sensitivity"),
        ]
        .iter()
        .filter_map(|(label, key)| Some(format!("{label} {}", score_text(&risk["scores"][*key])?)))
        .collect();
        let mut head = level.to_string();
        if let Some(product) = risk["product"].as_f64() {
            head.push_str(&format!(" · product {}", product.round() as i64));
        }
        if let Some(complexity) = risk["complexity"].as_str() {
            head.push_str(&format!(" · complexity {complexity}"));
        }
        Some(if scores.is_empty() {
            head
        } else {
            format!("{head} ({})", scores.join(" · "))
        })
    }

    /// What a person set the risk to at the gate, with the reason and whether it applied (a lower level is kept, not applied).
    pub fn risk_override_line(&self) -> Option<String> {
        let o = &self.requested["overrides"]["risk"];
        let level = o["level"].as_str()?;
        let reason = o["reason"].as_str().unwrap_or("no reason");
        if o["applied"].as_bool() == Some(true) {
            return Some(format!("you set {level}: applied ({reason})"));
        }
        let machine = self.requested["risk"]["machine"]
            .as_str()
            .or_else(|| self.requested["risk"]["level"].as_str())
            .unwrap_or("its");
        Some(format!(
            "you set {level}, below the machine's {machine}: kept as ground truth ({reason}); approvers and Ship read {machine}"
        ))
    }

    /// Why the machine raised the plan's risk after the plan was written (a step reaches the control plane); absent otherwise.
    pub fn risk_raised_line(&self) -> Option<String> {
        self.requested["riskRaised"]
            .as_str()
            .filter(|t| !t.trim().is_empty())
            .map(String::from)
    }

    /// How many names the plan needs and who may be among them, in the gate's words (an attestation); absent on a gate from before the rule.
    pub fn rule_line(&self) -> Option<String> {
        self.requested["approvalRule"]["text"]
            .as_str()
            .filter(|t| !t.trim().is_empty())
            .map(String::from)
    }

    /// Names the plan needs: its rule's, else two for a High-risk plan and one otherwise.
    pub(crate) fn names_needed(&self) -> u64 {
        self.requested["approvalRule"]["needed"].as_u64().unwrap_or(
            if self.requested["risk"]["level"].as_str() == Some("high") {
                2
            } else {
                1
            },
        )
    }

    /// The plan stage's checks in the order they ran: coverage, plan, risk, each `proceed`, `flag`, `ask` or `skipped`.
    pub fn checks(&self) -> Vec<(String, String)> {
        ["coverage", "plan", "risk"]
            .iter()
            .filter_map(|name| {
                Some((
                    name.to_string(),
                    self.requested["verdicts"][*name].as_str()?.to_string(),
                ))
            })
            .collect()
    }

    /// Who approved: the names kept on the open gate, else the ones the decision carried.
    pub fn approvers(&self) -> Vec<String> {
        let names = |v: &Value| -> Vec<String> {
            v.as_array()
                .map(|a| {
                    a.iter()
                        .filter_map(|n| n.as_str().map(String::from))
                        .collect()
                })
                .unwrap_or_default()
        };
        let open = names(&self.requested["approvers"]);
        if !open.is_empty() {
            return open;
        }
        match &self.response {
            Some(r) if r["approvers"].is_array() => names(&r["approvers"]),
            Some(r) => r["approver"]
                .as_str()
                .map(|n| vec![n.to_string()])
                .unwrap_or_default(),
            None => Vec::new(),
        }
    }

    /// `1 of 2 (ana)` on a High-risk plan that has a name and needs another; `approved by ana` once decided on one name.
    pub fn approvals_line(&self) -> Option<String> {
        let names: Vec<String> = self.approvers().iter().map(|n| plain(n, 80)).collect();
        if names.is_empty() {
            return None;
        }
        let needed = self.names_needed();
        if needed > 1 {
            return Some(format!(
                "{} of {needed} ({})",
                names.len(),
                names.join(", ")
            ));
        }
        Some(format!("approved by {}", names.join(", ")))
    }

    /// The reply a conversation gate would post on the ticket.
    pub fn reply(&self) -> Option<String> {
        self.requested["reply"]
            .as_str()
            .filter(|r| !r.trim().is_empty())
            .map(String::from)
    }

    /// The children a split gate proposes (empty at any other gate).
    pub fn split_children(&self) -> Vec<&Value> {
        self.requested["split"]["children"]
            .as_array()
            .map(|a| a.iter().collect())
            .unwrap_or_default()
    }

    pub fn archive_reason(&self) -> Option<String> {
        self.requested["archiveReason"].as_str().map(String::from)
    }

    /// The release question the machine asks after readiness ("safe to release now?"), as against the preview gate that comes first.
    pub fn is_ship_approval(&self) -> bool {
        self.requested["gate"].as_str() == Some("ship_approval")
    }

    /// The gate's state name, guessed from what was requested when the machine did not say.
    pub fn kind_or_guess(&self) -> &str {
        if let Some(kind) = &self.kind {
            return kind;
        }
        let r = &self.requested;
        if !r["questions"].is_null() {
            "awaiting_answers"
        } else if !r["cases"].is_null() || !r["tests"].is_null() {
            "awaiting_test_check"
        } else if !r["config"].is_null() {
            "awaiting_setup"
        } else if !r["rules"].is_null() {
            "reviewing_memory"
        } else if !r["design"]["gate"].is_null() {
            "awaiting_design"
        } else if !r["prUrl"].is_null() || !r["evidence"].is_null() {
            "awaiting_ship"
        } else {
            "awaiting_approval"
        }
    }
}

/// A file a stage run produced: a screenshot, a recording, the QA manifest.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Artifact {
    #[serde(default)]
    pub stage_run_id: Option<String>,
    pub kind: String,
    pub path: String,
    #[serde(default)]
    pub label: String,
}

/// One of test_design's cases: what it proves, how, and what verifying said about it.
#[derive(Clone, Debug, PartialEq)]
pub struct TestCase {
    pub title: String,
    pub criterion: Option<String>,
    pub approach: String,
    /// Verifying's verdict, once a run reported one for this title.
    pub result: Option<bool>,
}

/// One row of the Overview's criteria summary.
#[derive(Clone, Debug, PartialEq)]
pub struct CriterionRow {
    pub criterion: String,
    /// Whether the plan lists it; None while there is no plan yet.
    pub planned: Option<bool>,
    /// How many cases prove it.
    pub cases: usize,
    /// (passed, total) among its cases, once verifying ran.
    pub verify: Option<(usize, usize)>,
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct TaskEvent {
    pub task_id: String,
    pub kind: String,
    pub payload: Value,
    pub at: String,
    /// The v2.2 diagram's name(s) for the fact this row records; empty for a row it has no name for.
    #[serde(default)]
    pub names: Vec<String>,
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct TaskDetail {
    pub task: Task,
    pub stage_runs: Vec<StageRun>,
    pub approvals: Vec<Approval>,
    pub events: Vec<TaskEvent>,
    #[serde(default)]
    pub artifacts: Vec<Artifact>,
    /// Build's progress, live; absent from a machine that predates it and for a card that has not begun to build.
    #[serde(default)]
    pub build_progress: Option<BuildProgress>,
    /// The reports of the stages that have passed; absent from a machine that predates them.
    #[serde(default)]
    pub reports: Option<TaskReportsView>,
    /// The watched PR's checklist and clocks; absent from a machine that predates it, and null for a card with no ship cursor.
    #[serde(default)]
    pub ship: Option<ShipView>,
}

/// One checklist item of a watched PR: the machine's fixed id, whether it holds, and a flattened detail.
#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
pub struct ShipItem {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub ok: bool,
    #[serde(default)]
    pub detail: String,
}

/// What the machine says of the PR it is watching (`GET /tasks/:id`'s `ship`). Every field has a default, so a snapshot from an older machine still parses.
#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ShipView {
    #[serde(default)]
    pub pr: ShipPr,
    #[serde(default)]
    pub head: Option<String>,
    #[serde(default)]
    pub ready: bool,
    #[serde(default)]
    pub checklist: Vec<ShipItem>,
    #[serde(default)]
    pub auto_merge: ShipAutoMerge,
    #[serde(default)]
    pub review: ShipReview,
    #[serde(default)]
    pub fix_rounds: u64,
    #[serde(default)]
    pub queued: bool,
    #[serde(default)]
    pub quiet_since: Option<String>,
    #[serde(default)]
    pub last_event: Option<ShipEvent>,
}

#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
pub struct ShipPr {
    #[serde(default)]
    pub number: u64,
    #[serde(default)]
    pub url: String,
}

#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
pub struct ShipAutoMerge {
    #[serde(default)]
    pub allowed: bool,
    #[serde(default)]
    pub reason: String,
}

#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
pub struct ShipReview {
    /// Null: the machine could not read the rule, so a person merges.
    #[serde(default)]
    pub required: Option<bool>,
    #[serde(default)]
    pub by: Option<String>,
}

#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
pub struct ShipEvent {
    #[serde(default)]
    pub class: String,
    #[serde(default)]
    pub at: String,
}

impl Task {
    /// A card's cost where the board shows it: `$3.20 of $100.00` against its ceiling, `$3.20, exempt` when lifted, plain `$3.20` with no ceiling.
    pub fn cost_text(&self, spent: f64) -> String {
        match &self.budget {
            Some(b) if b.exempt => format!("${spent:.2}, exempt"),
            Some(TaskBudget {
                ceiling_usd: Some(ceiling),
                ..
            }) => format!("${spent:.2} of ${ceiling:.2}"),
            _ => format!("${spent:.2}"),
        }
    }
}

impl TaskDetail {
    /// What every run of this ticket cost so far; None when no run reported a cost.
    pub fn spent_usd(&self) -> Option<f64> {
        let costs: Vec<f64> = self.stage_runs.iter().filter_map(|r| r.cost_usd).collect();
        if costs.is_empty() {
            None
        } else {
            Some(costs.iter().sum())
        }
    }

    /// The gate the task waits at, with what the stage before it produced.
    pub fn open_approval(&self) -> Option<&Approval> {
        self.approvals.iter().rev().find(|a| a.decision.is_none())
    }

    /// The newest approval of `kind`, decided or not: the plan stays readable after `a`.
    pub fn latest_approval(&self, kind: &str) -> Option<&Approval> {
        self.approvals
            .iter()
            .rev()
            .find(|a| a.kind_or_guess() == kind)
    }

    /// The engine the running stage is on, as `codex:sol`; None when nothing runs on one.
    pub fn running_engine(&self) -> Option<&str> {
        self.stage_runs
            .iter()
            .rev()
            .find(|r| r.status == "running")?
            .engine
            .as_deref()
    }

    /// The newest run of `pack`, by the task states it runs in: a stage that ran keeps its engine.
    pub fn last_run_of(&self, pack: &PackInfo) -> Option<&StageRun> {
        self.stage_runs
            .iter()
            .rev()
            .find(|r| pack.states.contains(&r.stage))
    }

    /// The newest verifying run that reported per-case verdicts.
    fn case_results(&self) -> &[CaseResult] {
        self.stage_runs
            .iter()
            .rev()
            .find(|r| r.stage == "verifying" && !r.cases.is_empty())
            .map_or(&[], |r| r.cases.as_slice())
    }

    /// test_design's cases with verifying's verdict on each, in the order they were written.
    pub fn cases(&self) -> Vec<TestCase> {
        let requested = match self.cases_approval() {
            Some(a) => &a.requested,
            None => return Vec::new(),
        };
        let results = self.case_results();
        cases_of(requested)
            .into_iter()
            .map(|mut c| {
                c.result = results.iter().find(|r| r.title == c.title).map(|r| r.ok);
                c
            })
            .collect()
    }

    /// The gate that carries the cases: a legacy test check, else the plan gate that holds them.
    pub fn cases_approval(&self) -> Option<&Approval> {
        self.latest_approval("awaiting_test_check").or_else(|| {
            self.latest_approval("awaiting_approval")
                .filter(|a| a.requested["cases"].is_array())
        })
    }
}

/// `GET /packs`: the engine a pack runs on unless a task names another, and the ones it may.
#[derive(Deserialize, Clone, Debug, Default)]
pub struct PackEngines {
    #[serde(default)]
    pub default: String,
    #[serde(default)]
    pub allowed: Vec<String>,
}

/// One pack of `GET /packs`; `states` are the task states the pipeline runs it in.
#[derive(Deserialize, Clone, Debug)]
pub struct PackInfo {
    pub id: String,
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub engines: PackEngines,
    #[serde(default)]
    pub states: Vec<String>,
}

/// One engine of `GET /engines`: whether this machine has its credential, and what is missing.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct EngineInfo {
    pub id: String,
    #[serde(default)]
    pub model_id: String,
    #[serde(default)]
    pub available: bool,
    #[serde(default)]
    pub reason: Option<String>,
    /// This calendar month's recorded cost and the cap that binds the engine (None: no cap).
    /// Both absent from a machine from before engine caps.
    #[serde(default)]
    pub spent_this_month_usd: Option<f64>,
    #[serde(default)]
    pub budget_usd: Option<f64>,
}

impl EngineInfo {
    /// `$16.00 / $20.00`, `$3.10 / no cap`; None when the machine does not report the spend.
    pub fn month_line(&self) -> Option<String> {
        let spent = self.spent_this_month_usd?;
        Some(format!(
            "${spent:.2} / {}",
            self.budget_usd
                .map_or("no cap".to_string(), |b| format!("${b:.2}"))
        ))
    }

    /// At or past its monthly cap: the machine will not start it.
    pub fn at_cap(&self) -> bool {
        matches!((self.spent_this_month_usd, self.budget_usd), (Some(spent), Some(cap)) if spent >= cap)
    }
}

/// What the Engines section and its picker read, fetched together.
#[derive(Clone, Debug, Default)]
pub struct EngineCatalog {
    pub packs: Vec<PackInfo>,
    pub engines: Vec<EngineInfo>,
}

/// A row of the engine picker: `None` goes back to the default; `off` says why it cannot be picked.
#[derive(Clone, Debug, PartialEq)]
pub struct EngineChoice {
    pub engine: Option<String>,
    pub label: String,
    pub off: Option<String>,
}

impl EngineCatalog {
    /// The packs that run in a task and call a model, in registry order.
    pub fn task_packs(&self) -> Vec<&PackInfo> {
        self.packs
            .iter()
            .filter(|p| !p.states.is_empty() && p.kind != "script" && !p.engines.allowed.is_empty())
            .collect()
    }

    /// The picker for `pack`: the default first, then each allowed engine, the ones this machine
    /// cannot run kept but off with the reason.
    pub fn choices(&self, pack: &PackInfo) -> Vec<EngineChoice> {
        let mut rows = vec![EngineChoice {
            engine: None,
            label: format!("default ({})", pack.engines.default),
            off: None,
        }];
        for id in &pack.engines.allowed {
            let off = match self.engines.iter().find(|e| e.id == *id) {
                Some(e) if e.available => None,
                Some(e) => Some(
                    e.reason
                        .clone()
                        .unwrap_or_else(|| "no credential on this machine".into()),
                ),
                None => Some("unknown to this machine".into()),
            };
            let model = self
                .engines
                .iter()
                .find(|e| e.id == *id)
                .map(|e| e.model_id.clone())
                .unwrap_or_default();
            rows.push(EngineChoice {
                engine: Some(id.clone()),
                label: format!("{id}  {model}").trim_end().to_string(),
                off,
            });
        }
        rows
    }
}

/// The cases as test_design wrote them (`approach`, or `test` from older runs), no verdicts.
pub fn cases_of(requested: &Value) -> Vec<TestCase> {
    requested["cases"]
        .as_array()
        .map(|items| {
            items
                .iter()
                .filter_map(|item| {
                    Some(TestCase {
                        title: item["title"].as_str()?.to_string(),
                        criterion: item["criterion"].as_str().map(str::to_string),
                        approach: item["approach"]
                            .as_str()
                            .or_else(|| item["test"].as_str())
                            .unwrap_or_default()
                            .to_string(),
                        result: None,
                    })
                })
                .collect()
        })
        .unwrap_or_default()
}

/// One row per acceptance criterion: the plan's first, then the ticket's own that the plan
/// dropped. What the plan says, how many cases prove it, and what verifying found.
pub fn criteria_summary(detail: &TaskDetail) -> Vec<CriterionRow> {
    let plan = detail.latest_approval("awaiting_approval").map(|a| {
        a.requested["criteria"]
            .as_array()
            .map(|items| {
                items
                    .iter()
                    .filter_map(|i| i.as_str().map(str::to_string))
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default()
    });
    let mut names: Vec<String> = plan.clone().unwrap_or_default();
    for own in &detail.task.criteria {
        if !names.contains(own) {
            names.push(own.clone());
        }
    }
    let cases = detail.cases();
    names
        .into_iter()
        .map(|criterion| {
            let mine: Vec<&TestCase> = cases
                .iter()
                .filter(|c| c.criterion.as_deref() == Some(criterion.as_str()))
                .collect();
            let judged: Vec<bool> = mine.iter().filter_map(|c| c.result).collect();
            CriterionRow {
                planned: plan.as_ref().map(|p| p.contains(&criterion)),
                cases: mine.len(),
                verify: if judged.is_empty() {
                    None
                } else {
                    Some((judged.iter().filter(|ok| **ok).count(), judged.len()))
                },
                criterion,
            }
        })
        .collect()
}

/// `hh:mm` of an ISO timestamp, for history lines.
fn clock(iso: &str) -> &str {
    iso.get(11..16).unwrap_or("")
}

/// What happened to the plan, oldest first: each send-back with its reason, each edit, the
/// approval. One line each, `hh:mm  what`.
pub fn plan_history(detail: &TaskDetail) -> Vec<String> {
    let mut lines = Vec::new();
    for approval in detail
        .approvals
        .iter()
        .filter(|a| a.kind_or_guess() == "awaiting_approval")
    {
        if let Some(revisions) = approval.requested["revisions"].as_array() {
            for revision in revisions {
                let at = revision["at"].as_str().unwrap_or("");
                let mut fields: Vec<&str> = revision["after"]
                    .as_object()
                    .map(|o| o.keys().map(String::as_str).collect())
                    .unwrap_or_default();
                fields.sort_unstable();
                lines.push(format!(
                    "{}  {} edited",
                    clock(at),
                    if fields.is_empty() {
                        "plan".to_string()
                    } else {
                        fields.join(", ")
                    }
                ));
            }
        }
        if let (Some(decision), Some(at)) = (&approval.decision, approval.decided_at.as_deref()) {
            let what = match (decision.as_str(), &approval.reason) {
                _ if crate::gate::machine_answer(approval).is_some() => {
                    crate::gate::machine_answer(approval).unwrap_or_default()
                }
                ("sent_back", Some(reason)) => format!("sent back · {reason}"),
                ("sent_back", None) => "sent back".to_string(),
                ("rejected", Some(reason)) => format!("rejected · {reason}"),
                (other, _) => other.replace('_', " "),
            };
            lines.push(format!("{}  {what}", clock(at)));
        }
    }
    lines
}

/// What you can ask the machine to do about a PR, as `POST /github/prs/.../actions` takes it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PrAction {
    CiFix,
    Review,
    Address,
}

impl PrAction {
    pub fn wire(self) -> &'static str {
        match self {
            PrAction::CiFix => "ci_fix",
            PrAction::Review => "review",
            PrAction::Address => "address",
        }
    }
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct PrCheck {
    pub name: String,
    pub state: String,
    pub url: Option<String>,
}

/// A PR's checks rolled up: `none`, `pending`, `success` or `failure`, with the failed ones named.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct PrChecks {
    pub state: String,
    pub passed: u64,
    pub total: u64,
    pub failed: Vec<PrCheck>,
    /// Every check with its state, from machines that send them; the failed ones otherwise.
    #[serde(default)]
    pub all: Vec<PrCheck>,
}

/// One file of a task branch's diff against its base.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct DiffFile {
    pub path: String,
    /// `A`, `M`, `D` or `R`.
    pub status: String,
    pub added: u64,
    pub removed: u64,
}

/// `GET /tasks/:id/diff`: the branch against its base, and one file's patch when asked for.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct TaskDiff {
    pub base: String,
    pub head: String,
    pub files: Vec<DiffFile>,
    #[serde(default)]
    pub file: Option<String>,
    #[serde(default)]
    pub patch: Option<String>,
    /// The machine cut `patch` at its cap (512 KB).
    #[serde(default)]
    pub truncated: bool,
}

/// The PR task in flight for a PR, if any.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct PrTask {
    pub id: String,
    pub state: String,
    pub route: String,
}

fn unknown_merge_state() -> String {
    "UNKNOWN".to_string()
}

/// One open pull request involving you, as the machine's PR inbox shows it.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct PullRequest {
    pub repo: String,
    pub number: u64,
    pub title: String,
    pub url: String,
    pub author: String,
    pub mine: bool,
    #[allow(dead_code)] // the split already folds it in; kept for a future filter
    pub review_requested: bool,
    pub is_draft: bool,
    pub head_ref: String,
    #[allow(dead_code)]
    pub base_ref: String,
    pub from_fork: bool,
    pub review_decision: Option<String>,
    #[allow(dead_code)]
    pub mergeable: String,
    /// GitHub's own verdict on merging now (`CLEAN`, `BLOCKED`, `BEHIND`, `DIRTY`, ...); `UNKNOWN` from a machine that predates it.
    #[serde(default = "unknown_merge_state")]
    pub merge_state: String,
    pub checks: PrChecks,
    pub unresolved_threads: u64,
    /// The machine's split name; `split_enum` reads it.
    pub split: String,
    pub local_path: Option<String>,
    pub task: Option<PrTask>,
    pub updated_at: String,
}

impl PullRequest {
    /// `owner/name#12`: how a PR is told apart, and how a notice names it.
    pub fn key(&self) -> String {
        format!("{}#{}", self.repo, self.number)
    }

    pub fn split_enum(&self) -> Option<crate::pulls::PrSplit> {
        crate::pulls::PrSplit::from_wire(&self.split)
    }

    /// `✓ 3/3`, `◐ 2/3`, `✗ lint`, or `no checks`.
    pub fn checks_label(&self) -> String {
        match self.checks.state.as_str() {
            "none" => "no checks".to_string(),
            "failure" => {
                let names: Vec<&str> = self
                    .checks
                    .failed
                    .iter()
                    .map(|c| c.name.as_str())
                    .take(2)
                    .collect();
                let more = if self.checks.failed.len() > 2 {
                    format!(" +{}", self.checks.failed.len() - 2)
                } else {
                    String::new()
                };
                format!("✗ {}{more}", names.join(", "))
            }
            "pending" => format!("◐ {}/{}", self.checks.passed, self.checks.total),
            _ => format!("✓ {}/{}", self.checks.passed, self.checks.total),
        }
    }

    /// `draft`, `approved`, `changes requested`, `review needed` or `no review`.
    pub fn review_label(&self) -> &'static str {
        if self.is_draft {
            return "draft";
        }
        match self.review_decision.as_deref() {
            Some("APPROVED") => "approved",
            Some("CHANGES_REQUESTED") => "changes requested",
            Some("REVIEW_REQUIRED") => "review needed",
            _ => "no review",
        }
    }
}

/// `GET /github/prs` and the `github.prs` stream event; `GET /github/prs/all` and the
/// `github.prs.all` event carry the same shape.
#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct PrSnapshot {
    pub prs: Vec<PullRequest>,
    pub polled_at: Option<String>,
    pub error: Option<String>,
    /// The clones the machine runs or ran lately; an older machine sends none.
    #[serde(default)]
    pub clones: Vec<CloneStatus>,
}

/// One `git clone` the machine was asked for: running, or ended within the last ten minutes.
#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct CloneStatus {
    pub repo: String,
    pub dest: String,
    /// `cloning`, `done` or `failed`.
    pub state: String,
    pub started_at: String,
    #[serde(default)]
    pub finished_at: Option<String>,
    #[serde(default)]
    pub error: Option<String>,
}

impl CloneStatus {
    pub fn is_cloning(&self) -> bool {
        self.state == "cloning"
    }

    pub fn is_failed(&self) -> bool {
        self.state == "failed"
    }

    /// What went wrong, in the line git ends on.
    pub fn error_line(&self) -> String {
        self.error
            .as_deref()
            .and_then(|e| e.lines().rev().find(|l| !l.trim().is_empty()))
            .unwrap_or("unknown error")
            .trim()
            .to_string()
    }
}

/// Someone on Slack: you, an author, a bot.
#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct SlackUser {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub is_bot: bool,
}

/// One earlier message of a thread or DM, for the pane and the reply editor's context.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackMessage {
    pub ts: String,
    pub user: SlackUser,
    pub text: String,
}

/// Where a message was posted: `kind` is `channel`, `group`, `dm` or `mpim`.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackChannel {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub kind: String,
}

/// Something the message points at: a PR, an issue, a Jira key or a bare URL.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct SlackRef {
    pub kind: String,
    #[serde(rename = "ref")]
    pub reference: String,
}

/// What the triage pass (or a rule) decided about an item.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackTriage {
    /// `P0` … `P3`.
    pub priority: String,
    /// `blocker`, `decision`, `question`, `request`, `fyi`, `social` or `automated`.
    pub category: String,
    #[serde(default)]
    pub expects_reply: bool,
    /// One line for the row: what they want from you.
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub why: String,
    #[serde(default)]
    pub draft: Option<String>,
    #[serde(default)]
    pub refs: Vec<SlackRef>,
    #[serde(default)]
    pub deadline: Option<String>,
    /// `model` or `rules`.
    #[serde(default)]
    pub by: String,
    #[serde(default)]
    pub triaged_at: String,
    /// You set the priority by hand; re-triage keeps it.
    #[serde(default)]
    pub overridden: bool,
}

/// The PR a message mentions, with the split the Pulls inbox has it in.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackLinkedPr {
    pub repo: String,
    pub number: u64,
    pub split: String,
}

/// What an item is cross-linked to: a PR it mentions, the ticket made from it.
#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct SlackLinked {
    #[serde(default)]
    pub pr: Option<SlackLinkedPr>,
    #[serde(default)]
    pub task_id: Option<String>,
}

fn one() -> u64 {
    1
}

/// One thing in your Slack inbox: a message, or a thread's worth of them collapsed into one.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackItem {
    /// `<channel id>:<message ts>`; stable across polls.
    pub id: String,
    /// `mention`, `dm`, `thread_reply`, `reaction`, `watch` or `automated`.
    #[serde(default)]
    pub kind: String,
    pub channel: SlackChannel,
    pub author: SlackUser,
    /// The latest message's text, already plain.
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub thread_ts: Option<String>,
    #[serde(default)]
    pub context: Vec<SlackMessage>,
    #[serde(default)]
    pub permalink: String,
    /// The latest message's time, ISO.
    pub ts: String,
    /// Why it is in your inbox: `me`, `usergroup:S…`, `broadcast:here`, `keyword:…`, …
    #[serde(default)]
    pub matched: Vec<String>,
    /// Messages collapsed into this item.
    #[serde(default = "one")]
    pub count: u64,
    /// Replies in the thread since the item's first message.
    #[serde(default)]
    pub replies: u64,
    #[serde(default)]
    #[allow(dead_code)] // the split already folds it in
    pub you_replied: bool,
    #[serde(default)]
    #[allow(dead_code)] // the machine's read state; the board does not act on it yet
    pub seen_at: Option<String>,
    #[serde(default)]
    pub done_at: Option<String>,
    #[serde(default)]
    pub snoozed_until: Option<String>,
    /// The thread moved after you cleared it.
    #[serde(default)]
    pub reopened_at: Option<String>,
    /// When a reply is due under the SLA for its priority, ISO; None when none is expected
    /// or the item is cleared. The machine computes it; the board only shows it.
    #[serde(default)]
    pub due_at: Option<String>,
    /// `due_at` has passed with no reply from you.
    #[serde(default)]
    pub overdue: bool,
    #[serde(default)]
    pub triage: Option<SlackTriage>,
    /// The machine's split name; `split_enum` reads it.
    pub split: String,
    #[serde(default)]
    pub linked: SlackLinked,
    /// The thread as the conversation machine holds it; absent from a machine older than wave 17.
    #[serde(default)]
    pub conversation: Option<SlackConversation>,
    /// The draft that waits for your tap on this thread; absent when none waits.
    #[serde(default)]
    pub draft: Option<SlackDraft>,
}

/// A draft waiting for a tap: what it is and when it expires.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackDraft {
    /// The draft's id and the hash of its text: sent back with the reply, so a tap settles only the draft you saw.
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub hash: String,
    #[serde(default)]
    pub kind: String,
    /// The text a tap on this draft sends (the machine's current outbound draft: a reply, questions, a status, the shipped summary). Absent in a snapshot from before it was sent.
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub expires_at: String,
}

#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct SlackSubScore {
    #[serde(default)]
    pub score: f64,
    #[serde(default)]
    pub confidence: f64,
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackClassification {
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub confidence: f64,
    /// `model` or `person`.
    #[serde(default)]
    pub by: String,
    /// `ask`: the machine is not sure and waits for you.
    #[serde(default)]
    pub verdict: Option<String>,
    #[serde(default)]
    pub total: Option<f64>,
    #[serde(default)]
    pub knock_out: Option<String>,
    #[serde(default)]
    pub scores: BTreeMap<String, SlackSubScore>,
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackSource {
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub key: String,
}

#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackRelation {
    /// `related_to_in_progress`, `related_to_backlog`, `new_candidate`, `none` or `ask`.
    #[serde(rename = "type", default)]
    pub kind: String,
    #[serde(default)]
    pub target: Option<String>,
    #[serde(default)]
    pub confidence: f64,
    #[serde(default)]
    pub by: String,
    #[serde(default)]
    pub other_source: Option<SlackSource>,
}

/// One candidate the relation decision saw; a target you set must be one of these.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackShortlistEntry {
    #[serde(default)]
    pub slot: u64,
    pub id: String,
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub other_source: Option<SlackSource>,
    #[serde(default)]
    pub title: Option<String>,
}

/// What the board reads of the machine's conversation object: no history, only what it shows.
#[derive(Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct SlackConversation {
    #[serde(default)]
    pub private: bool,
    #[serde(default)]
    pub classification: Option<SlackClassification>,
    #[serde(default)]
    pub relation: Option<SlackRelation>,
    #[serde(default)]
    pub shortlist: Vec<SlackShortlistEntry>,
    /// How many secrets were cut from this thread's messages.
    #[serde(default)]
    pub redactions: u64,
}

/// The priorities in order; `priority_step` walks them.
pub const SLACK_PRIORITIES: [&str; 4] = ["P0", "P1", "P2", "P3"];

impl SlackItem {
    pub fn split_enum(&self) -> Option<crate::slack::SlackSplit> {
        crate::slack::SlackSplit::from_wire(&self.split)
    }

    /// Triage's priority, `P0` … `P3`; None until triage ran.
    pub fn priority(&self) -> Option<&str> {
        self.triage.as_ref().map(|t| t.priority.as_str())
    }

    /// 0 for P0 … 3 for P3, 4 when untriaged: lower sorts first.
    pub fn priority_rank(&self) -> usize {
        self.priority()
            .and_then(|p| SLACK_PRIORITIES.iter().position(|x| *x == p))
            .unwrap_or(SLACK_PRIORITIES.len())
    }

    /// P0 or P1: what counts on the badge and raises a notice.
    pub fn urgent(&self) -> bool {
        self.priority_rank() <= 1
    }

    /// Triage's one-line summary, or the message's first line until triage ran.
    pub fn summary(&self) -> &str {
        match self
            .triage
            .as_ref()
            .map(|t| t.summary.as_str())
            .filter(|s| !s.is_empty())
        {
            Some(summary) => summary,
            None => self.text.lines().next().unwrap_or(""),
        }
    }

    /// `#channel`, `dm` or `group dm`: how the row and the pane name where it was said.
    pub fn channel_label(&self) -> String {
        match self.channel.kind.as_str() {
            "dm" => "dm".to_string(),
            "mpim" => "group dm".to_string(),
            _ => format!("#{}", self.channel.name),
        }
    }

    pub fn age(&self, now: u64) -> String {
        age(&self.ts, now)
    }

    /// Seconds until the reply is due; negative once it is past. None without a `due_at`.
    pub fn due_in(&self, now: u64) -> Option<i64> {
        let due = unix_secs(self.due_at.as_deref()?)?;
        Some(due as i64 - now as i64)
    }

    /// `due in 12m` or `overdue 40m`, for the pane; None without a `due_at`.
    pub fn due_label(&self, now: u64) -> Option<String> {
        let left = self.due_in(now)?;
        Some(if self.overdue || left < 0 {
            format!("overdue {}", age_secs(left.unsigned_abs()))
        } else {
            format!("due in {}", age_secs(left as u64))
        })
    }

    /// Due within five minutes and not yet overdue: the row's age turns yellow.
    pub fn due_soon(&self, now: u64) -> bool {
        !self.overdue
            && self
                .due_in(now)
                .is_some_and(|left| (0..=300).contains(&left))
    }

    /// The ticket made from this item, if any.
    pub fn task_id(&self) -> Option<&str> {
        self.linked.task_id.as_deref()
    }
}

/// The priority one step up (`!`) or down (`-`) from `current`; None at either end.
pub fn priority_step(current: &str, up: bool) -> Option<&'static str> {
    let i = SLACK_PRIORITIES.iter().position(|p| *p == current)?;
    let next = if up { i.checked_sub(1)? } else { i + 1 };
    SLACK_PRIORITIES.get(next).copied()
}

/// A handle, broadcast, keyword or channel the inbox treats as addressed to you.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SlackWatch {
    pub id: String,
    /// `usergroup`, `broadcast`, `keyword` or `channel`.
    pub kind: String,
    pub value: String,
    pub label: String,
    /// Channel ids a keyword is limited to; empty means everywhere.
    #[serde(default)]
    pub channels: Vec<String>,
    pub enabled: bool,
    /// Ships with the machine; can be switched off, not deleted.
    #[serde(default)]
    pub builtin: bool,
    /// A floor for triage: an item matching this watch is at least this priority.
    #[serde(default)]
    pub priority: Option<String>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract
    pub created_at: String,
}

fn socket_off() -> String {
    "off".to_string()
}

/// `GET /slack/items` and the `slack.items` stream event: the items, the watches, and how
/// the poll and the socket are doing.
#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct SlackSnapshot {
    #[serde(default)]
    pub items: Vec<SlackItem>,
    #[serde(default)]
    pub watches: Vec<SlackWatch>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the pane names you by the author field
    pub me: Option<SlackUser>,
    pub polled_at: Option<String>,
    pub error: Option<String>,
    /// The Socket Mode websocket: `connected`, `disconnected`, or `off` without an app token.
    #[serde(default = "socket_off")]
    pub socket: String,
    /// The reply SLA in effect, seconds by priority (rules file `## SLA`); 0 or missing means none.
    #[serde(default)]
    pub sla: BTreeMap<String, u64>,
    /// Now is inside the rules file's quiet hours: only a P0 raises a notice.
    #[serde(default)]
    pub quiet: bool,
    /// `opted_in` or `all` (the machine's `MACHINE_SLACK_SCOPE`); absent from a machine older than wave 17.
    #[serde(default)]
    pub scope: Option<String>,
    /// How many conversations are opted in, so an empty view can say why.
    #[serde(default)]
    pub opted_in: Option<u64>,
}

impl SlackSnapshot {
    /// The SLA for a priority in seconds; 0 when there is none (or no priority yet).
    pub fn sla_for(&self, priority: Option<&str>) -> u64 {
        priority.and_then(|p| self.sla.get(p).copied()).unwrap_or(0)
    }
}

/// The SLA targets in priority order, `10m/30m/1h/1h`; `–` for a priority without one.
pub fn sla_targets(sla: &BTreeMap<String, u64>) -> String {
    SLACK_PRIORITIES
        .iter()
        .map(|p| match sla.get(*p).copied().unwrap_or(0) {
            0 => NONE.to_string(),
            secs => age_secs(secs),
        })
        .collect::<Vec<_>>()
        .join("/")
}

/// `GET /slack/usergroups` and `GET /slack/channels`: one choice for the watch picker.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct SlackOption {
    pub id: String,
    pub label: String,
}

/// One day of the Slack metrics window.
#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct SlackDay {
    #[allow(dead_code)] // part of the contract; the Floor shows the window totals
    pub day: String,
    #[allow(dead_code)]
    pub items: u64,
    #[allow(dead_code)]
    pub replied: u64,
}

/// `GET /slack/metrics?since=7d|30d`: how fast you answer, by priority.
#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct SlackMetrics {
    #[allow(dead_code)] // part of the contract; the Floor header already names the windows
    pub since: String,
    #[serde(default)]
    pub items: BTreeMap<String, u64>,
    #[serde(default)]
    pub replied: BTreeMap<String, u64>,
    #[serde(default)]
    pub within_hour: u64,
    /// Of those replied, how many inside their priority's SLA, by priority.
    #[serde(default)]
    pub within_sla: BTreeMap<String, u64>,
    /// The SLA in effect, seconds by priority, as the rules file sets it.
    #[serde(default)]
    pub sla: BTreeMap<String, u64>,
    /// Seconds from the message to your reply, by priority.
    #[serde(default)]
    pub time_to_reply: BTreeMap<String, Stats>,
    #[serde(default)]
    #[allow(dead_code)] // part of the contract
    pub by_day: Vec<SlackDay>,
}

impl SlackMetrics {
    pub fn total_items(&self) -> u64 {
        self.items.values().sum()
    }

    pub fn total_replied(&self) -> u64 {
        self.replied.values().sum()
    }

    /// The share of replies that came within an hour, 0..=1; None with nothing replied.
    pub fn within_hour_rate(&self) -> Option<f64> {
        let replied = self.total_replied();
        (replied > 0).then(|| self.within_hour as f64 / replied as f64)
    }

    /// For one priority: how many replies came inside its SLA, and that as a share of the
    /// replies; the share is None with nothing replied.
    pub fn within_sla_of(&self, priority: &str) -> (u64, Option<f64>) {
        let within = self.within_sla.get(priority).copied().unwrap_or(0);
        let replied = self.replied.get(priority).copied().unwrap_or(0);
        (
            within,
            (replied > 0).then(|| within as f64 / replied as f64),
        )
    }
}

/// Messages on the machine's `/events` stream.
#[derive(Deserialize, Debug)]
#[serde(tag = "type")]
pub enum StreamMessage {
    #[serde(rename = "task.updated")]
    Updated { task: Task },
    #[serde(rename = "task.event")]
    Event { event: TaskEvent },
    #[serde(rename = "task.deleted")]
    Deleted { id: String },
    /// A stage container is running: follow it in the task's watch tab.
    #[serde(rename = "stage.started", rename_all = "camelCase")]
    StageStarted {
        task_id: String,
        label: String,
        cwd: String,
        container: String,
    },
    /// The task is done or deleted: its watch tab can go.
    #[serde(rename = "task.closed")]
    Closed { id: String },
    /// A spend crossed 80, 90 or 100% of a ceiling.
    #[serde(rename = "budget.alert")]
    BudgetAlert { alert: BudgetAlert },
    /// The PR inbox changed; the whole snapshot rides along.
    #[serde(rename = "github.prs")]
    Prs { snapshot: PrSnapshot },
    /// Every open PR in the repos you can reach changed; the whole snapshot rides along.
    #[serde(rename = "github.prs.all")]
    PrsAll { snapshot: PrSnapshot },
    /// The Slack inbox changed; the whole snapshot rides along, watches included.
    #[serde(rename = "slack.items")]
    Slack { snapshot: SlackSnapshot },
    /// The task's PR merged: what shipped and where.
    #[serde(rename = "task.shipped")]
    TaskShipped { shipped: TaskShipped },
}

/// `task.shipped`: the merged PR and the evidence behind it (web urls only).
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TaskShipped {
    pub id: String,
    pub title: String,
    pub pr_url: String,
    pub number: u64,
    #[serde(default)]
    pub merged_sha: Option<String>,
    #[serde(default)]
    pub format: Option<String>,
    #[serde(default)]
    pub how_to_verify: Option<String>,
    #[serde(default)]
    pub at: String,
}

/// `budget.alert`: a task's, a repo's month's, the day's or an engine's monthly spend passing a threshold.
#[derive(Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BudgetAlert {
    pub scope: String,
    /// None for an engine alert from a `POST /runs` call, which has no task.
    pub task_id: Option<String>,
    pub repo: Option<String>,
    /// The engine or credential an `engine` alert's cap names.
    #[serde(default)]
    pub engine: Option<String>,
    pub pct: u8,
    pub spent_usd: f64,
    pub limit_usd: f64,
}

impl BudgetAlert {
    /// `repo luna-tui at 90%: $18.00 of $20.00 this month`; `engine openai at 80%: …`.
    pub fn line(&self) -> String {
        let repo = self
            .repo
            .as_deref()
            .and_then(|p| p.trim_end_matches('/').rsplit('/').next());
        let (what, when) = match self.scope.as_str() {
            "task" => (
                format!("task #{}", short_id(self.task_id.as_deref().unwrap_or("?"))),
                "",
            ),
            "repo" => (format!("repo {}", repo.unwrap_or("?")), " this month"),
            "engine" => {
                let engine = self.engine.as_deref().unwrap_or("?");
                (
                    repo.map_or_else(
                        || format!("engine {engine}"),
                        |repo| format!("engine {engine} in {repo}"),
                    ),
                    " this month",
                )
            }
            _ => ("the day".to_string(), ""),
        };
        format!(
            "{what} at {}%: ${:.2} of ${:.2}{when}",
            self.pct, self.spent_usd, self.limit_usd
        )
    }
}

/// Median and 90th percentile; `None` when there is no data.
#[derive(Deserialize, Clone, Debug, Default)]
pub struct Stats {
    pub median: Option<f64>,
    pub p90: Option<f64>,
}

#[derive(Deserialize, Clone, Debug, Default)]
pub struct StageStats {
    pub median: Option<f64>,
    pub p90: Option<f64>,
    pub runs: u64,
}

#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct TaskCounts {
    pub created: u64,
    pub closed: u64,
    pub open: u64,
    pub waiting_on_you: u64,
    pub running: u64,
    pub queued: u64,
}

#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct CycleTime {
    pub task: Stats,
    pub per_stage: BTreeMap<String, StageStats>,
}

#[derive(Deserialize, Clone, Debug, Default)]
pub struct FirstPass {
    pub verifying: Option<f64>,
    pub ci_watch: Option<f64>,
    pub implementing: Option<f64>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct Reason {
    pub reason: String,
    pub count: u64,
}

#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct Escalations {
    pub rate: Option<f64>,
    pub top_reasons: Vec<Reason>,
}

#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct RetryStats {
    pub per_task: Stats,
}

#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct Cost {
    pub total_usd: f64,
    pub per_task_usd: Stats,
    pub by_stage: BTreeMap<String, f64>,
}

#[derive(Deserialize, Clone, Debug, Default)]
pub struct Slots {
    pub max: u64,
    pub active: u64,
    /// Taking no new work: running stages finish, the queue waits.
    #[serde(default)]
    pub draining: bool,
}

/// `GET /health`: liveness, and the stage pool since the machine learned to drain.
#[derive(Deserialize, Clone, Debug, Default)]
pub struct Health {
    #[allow(dead_code)] // part of the contract; the board reads the pool, not the liveness bit
    pub ok: bool,
    #[serde(default)]
    pub slots: Slots,
}

#[derive(Deserialize, Clone, Debug, Default)]
pub struct QueueStats {
    pub depth: u64,
    pub slots: Slots,
    pub utilisation: Option<f64>,
}

/// One repo's row of `GET /metrics?groupBy=repo`.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct RepoMetrics {
    /// The checkout's path; `None` for the tasks with no repo.
    pub repo: Option<String>,
    pub tasks: TaskCounts,
    pub escalation_rate: Option<f64>,
    pub first_pass_verifying: Option<f64>,
    pub cost_usd: f64,
}

impl RepoMetrics {
    /// The last path segment, or `(none)` for the tasks with no repo.
    pub fn name(&self) -> &str {
        self.repo
            .as_deref()
            .and_then(|p| p.trim_end_matches('/').rsplit('/').next())
            .filter(|n| !n.is_empty())
            .unwrap_or("(none)")
    }
}

/// One repository's sandbox image and code graph, a row of `GET /repos`. The base's name and the failures are text from outside: they are
/// shown through `plain`, never as markup or with control characters.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct RepoHealth {
    pub repo: String,
    pub image: ImageHealth,
    pub graph: GraphHealth,
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct ImageHealth {
    pub in_use: String,
    pub base: Option<String>,
    pub built_at: Option<String>,
    pub last_failure: Option<String>,
    /// A base the repository names that nobody approved yet; it runs on the machine's image until you approve it.
    #[serde(default)]
    pub pending_base: Option<String>,
    /// A Dockerfile the repository's devcontainer.json builds from that nobody approved yet (this exact content).
    #[serde(default)]
    pub pending_dockerfile: Option<PendingDockerfile>,
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct PendingDockerfile {
    /// Repo-relative path, for display.
    pub path: String,
    /// `dockerfile=sha256:<hex>`: what the machine takes as the base to approve.
    pub key: String,
    /// An earlier Dockerfile was approved; this one differs.
    #[serde(default)]
    pub changed: bool,
}

impl PendingDockerfile {
    /// `sha256:` and the first 12 hex characters of the key: enough to compare by eye, not the whole hash.
    pub fn short_sha(&self) -> String {
        let hex = self
            .key
            .strip_prefix("dockerfile=sha256:")
            .unwrap_or(&self.key);
        format!(
            "sha256:{}",
            plain(&hex.chars().take(12).collect::<String>(), 12)
        )
    }

    /// `Dockerfile <path> sha256:<12>`, as both the Floor line and the approval box show it.
    pub fn label(&self) -> String {
        format!("Dockerfile {} {}", plain(&self.path, 80), self.short_sha())
    }
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct GraphHealth {
    pub on: bool,
    pub commit: Option<String>,
    pub behind: Option<u64>,
    pub graphify: Option<String>,
    pub built_at: Option<String>,
    pub building: bool,
    pub last_failure: Option<String>,
}

/// Text from outside on one line: control characters become spaces, at most `max` characters.
pub fn plain(text: &str, max: usize) -> String {
    let flat = crate::text::sanitize(text, false);
    let flat = flat.split_whitespace().collect::<Vec<_>>().join(" ");
    if flat.chars().count() <= max {
        flat
    } else {
        format!(
            "{}…",
            flat.chars().take(max.saturating_sub(1)).collect::<String>()
        )
    }
}

impl RepoHealth {
    pub fn name(&self) -> &str {
        self.repo
            .trim_end_matches('/')
            .rsplit('/')
            .next()
            .filter(|n| !n.is_empty())
            .unwrap_or("(none)")
    }

    /// The image in one line: the machine's, or its own with its base, when it was built and the last failure.
    pub fn image_line(&self, now: u64) -> String {
        let i = &self.image;
        let mut line = match &i.base {
            Some(base) => format!(
                "image: own on {} ({})",
                plain(base, 40),
                plain(&i.in_use, 40)
            ),
            None => "image: machine's".to_string(),
        };
        if let Some(at) = &i.built_at {
            line.push_str(&format!(" · built {} ago", age(at, now)));
        }
        if let Some(why) = &i.last_failure {
            line.push_str(&format!(" · build failed: {}", plain(why, 60)));
        }
        line
    }

    /// The base waiting for approval, on its own line, with the key: approving trusts that image with the stage's credential.
    pub fn pending_line(&self) -> Option<String> {
        if let Some(base) = self.image.pending_base.as_ref() {
            return Some(format!(
                "base waiting for you: {} (A approves; it will run with the stage's credential)",
                plain(base, 80)
            ));
        }
        self.image.pending_dockerfile.as_ref().map(|d| {
            let what = if d.changed {
                "Dockerfile changed since you approved"
            } else {
                "Dockerfile waiting for you"
            };
            format!(
                "{what}: {} {} (A approves; its build runs with network access)",
                plain(&d.path, 80),
                d.short_sha()
            )
        })
    }

    /// The graph in one line: off, building, or its commit, distance, Graphify, age and last failure.
    pub fn graph_line(&self, now: u64) -> String {
        let g = &self.graph;
        if !g.on {
            return "graph: off".to_string();
        }
        let mut line = match &g.commit {
            Some(commit) => format!(
                "graph: {}",
                plain(&commit.chars().take(7).collect::<String>(), 7)
            ),
            None => "graph: none yet".to_string(),
        };
        if let Some(behind) = g.behind {
            line.push_str(&format!(" · {behind} behind"));
        }
        if let Some(v) = &g.graphify {
            line.push_str(&format!(" · graphify {}", plain(v, 16)));
        }
        if let Some(at) = &g.built_at {
            line.push_str(&format!(" · built {} ago", age(at, now)));
        }
        if g.building {
            line.push_str(" · building");
        }
        if let Some(why) = &g.last_failure {
            line.push_str(&format!(" · failed: {}", plain(why, 60)));
        }
        line
    }
}

/// One engine's row of `GET /metrics?groupBy=engine`. Unknown keys (`meanDurationMs`) are ignored.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct EngineMetrics {
    /// None for host-only stages and runs from before engines.
    pub engine: Option<String>,
    pub stage_runs: u64,
    pub first_pass_rate: Option<f64>,
    pub escalations: u64,
    pub rate_limited: u64,
    pub mean_turns: Option<f64>,
    pub cost_usd: f64,
}

impl EngineMetrics {
    /// The engine's id, or `(none)` for the runs on none.
    pub fn name(&self) -> &str {
        self.engine.as_deref().unwrap_or("(none)")
    }
}

/// Gates answered within their SLA over gates answered, and the median wait per gate state.
#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct GateMetrics {
    pub within_sla: Option<f64>,
    pub answered: u64,
    #[serde(default)]
    pub wait_ms: BTreeMap<String, Stats>,
}

/// `GET /metrics?since=7d|30d`. Unknown keys are ignored so a newer machine still loads.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Metrics {
    pub since: String,
    /// Set when the numbers are one repo's (`?repo=`).
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; the Floor keeps its own focus
    pub repo: Option<String>,
    /// One row per repo, when asked for with `?groupBy=repo`.
    #[serde(default)]
    pub by_repo: Option<Vec<RepoMetrics>>,
    /// One row per engine, when asked for with `?groupBy=engine`; absent from older machines.
    #[serde(default)]
    pub by_engine: Option<Vec<EngineMetrics>>,
    #[allow(dead_code)] // part of the contract; the view only shows the start of the window
    pub until: String,
    pub tasks: TaskCounts,
    pub cycle_time_ms: CycleTime,
    pub first_pass_rate: FirstPass,
    pub escalations: Escalations,
    pub retries: RetryStats,
    pub cost: Cost,
    pub queue: QueueStats,
    /// Absent from machines that predate the gate SLA.
    #[serde(default)]
    pub gates: GateMetrics,
    /// The v2.2 diagram's flow numbers; absent from machines that predate wave 8. Parsed, not shown yet.
    #[serde(default)]
    #[allow(dead_code)] // part of the contract; no view yet
    pub flow: Option<FlowMetrics>,
}

/// A number and the count it rests on.
#[derive(Deserialize, Clone, Debug, Default)]
#[allow(dead_code)]
pub struct FlowCount {
    pub value: Option<f64>,
    pub n: u64,
    /// Why the value is null, when the machine says (a failed change is not recorded yet).
    #[serde(default)]
    pub reason: Option<String>,
}

/// `Stats` and the count it rests on.
#[derive(Deserialize, Clone, Debug, Default)]
#[allow(dead_code)]
pub struct FlowStats {
    pub median: Option<f64>,
    pub p90: Option<f64>,
    pub n: u64,
}

#[derive(Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
pub struct FlowMetrics {
    pub plan_cycle_ms: FlowStats,
    pub coverage_rounds: FlowCount,
    pub build_runs: FlowCount,
    pub lead_time_ms: FlowStats,
    pub merges_per_week: FlowCount,
    pub change_failure_rate: FlowCount,
    pub time_to_restore_ms: FlowCount,
}

const NONE: &str = "–";

/// Milliseconds as `450ms`, `1.2s`, `34m`, `1.5h`; `–` when there is no data.
pub fn fmt_ms(ms: Option<f64>) -> String {
    let Some(ms) = ms else {
        return NONE.to_string();
    };
    let (value, unit) = if ms < 1000.0 {
        return format!("{ms:.0}ms");
    } else if ms < 60_000.0 {
        (ms / 1000.0, "s")
    } else if ms < 3_600_000.0 {
        (ms / 60_000.0, "m")
    } else {
        (ms / 3_600_000.0, "h")
    };
    let number = if value < 10.0 {
        format!("{value:.1}").trim_end_matches(".0").to_string()
    } else {
        format!("{value:.0}")
    };
    format!("{number}{unit}")
}

/// A 0..1 share as `83%`; `–` when there is no data.
pub fn fmt_pct(share: Option<f64>) -> String {
    share.map_or(NONE.to_string(), |s| format!("{:.0}%", s * 100.0))
}

/// Dollars as `$1.23`; `–` when there is no data.
pub fn fmt_usd(usd: Option<f64>) -> String {
    usd.map_or(NONE.to_string(), |u| format!("${u:.2}"))
}

/// The spend above which a card gets its dim `$`: the p90 over the loaded tickets that have
/// spent anything, and only once there are three of them to compare.
pub fn spend_p90(tasks: &[Task]) -> Option<f64> {
    let mut spends: Vec<f64> = tasks.iter().filter_map(|t| t.spent_usd).collect();
    if spends.len() < 3 {
        return None;
    }
    spends.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    // Linear interpolation between ranks (R-7), so a handful of tickets still has a p90
    // below its most expensive one.
    let position = 0.9 * (spends.len() - 1) as f64;
    let (lower, upper) = (position.floor() as usize, position.ceil() as usize);
    let fraction = position - lower as f64;
    Some(spends[lower] + (spends[upper] - spends[lower]) * fraction)
}

/// How a task reads on the board. Declared most urgent first, which is the sort order.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub enum Look {
    Escalated,
    NeedsYou,
    Stale,
    Working,
    Queued,
    Paused,
    /// A PR card waiting in Ship until its PR is merged or closed: idle, never stale.
    Watching,
    Draft,
    Done,
    /// Ended without shipping or closing: dimmed in Done.
    Archived,
}

impl Look {
    /// Whether the person has something to do here: a gate waiting, or an escalation. The header's
    /// `N need you`, the column tallies and the jump key all count this.
    pub fn needs_person(self) -> bool {
        matches!(self, Look::NeedsYou | Look::Escalated)
    }
}

/// A ticket's archive reason as the detail says it: the machine's own (`split`, `cancelled`) in words, a reason the picker sends as it is.
pub fn archived_words(reason: &str) -> &str {
    match reason {
        "split" => "split into smaller changes",
        "cancelled" => "cancelled before it started",
        other => other,
    }
}

/// Why a ticket may be archived, in the order the picker lists them: the machine's `ArchiveReason` a person picks (not `split` or `cancelled`, which only the machine and the board's move write).
pub const ARCHIVE_REASONS: [(&str, &str); 7] = [
    ("duplicate", "duplicate of another ticket"),
    ("sla_expired", "nobody answered in time"),
    ("rejected", "decided against"),
    ("not_for_agent", "not work for an agent"),
    ("pr_closed", "its PR was closed"),
    ("no_setup", "nobody set the repository up in time"),
    ("no_answer", "nobody answered the questions in time"),
];

/// The reasons a Build escalation is decided with, in the order the correction picker lists them: the machine's six.
pub const ESCALATION_REASONS: [(&str, &str); 6] = [
    ("plan_wrong", "the plan cannot be built as written"),
    ("env_broken", "a service, tool or the container is at fault"),
    ("flaky_tests", "a test flips on unchanged code"),
    ("too_complex", "bigger than the plan allowed for"),
    ("undeclared_scope", "needs files the plan does not name"),
    ("other", "none of these, or it does not say"),
];

/// One scenario's state while Build runs.
#[derive(Deserialize, Clone, Debug)]
pub struct ScenarioState {
    pub id: String,
    pub state: String,
}

#[derive(Deserialize, Clone, Debug)]
pub struct BuildLimits {
    pub max_iterations: u64,
    pub max_tokens: u64,
    pub max_minutes: f64,
}

#[derive(Deserialize, Clone, Debug)]
pub struct BuildBudget {
    pub iterations: u64,
    #[serde(default)]
    pub tokens: Option<u64>,
    pub minutes: f64,
    pub limits: BuildLimits,
}

#[derive(Deserialize, Clone, Debug)]
pub struct BuildCheckpoint {
    pub sha: String,
    pub follows: String,
}

/// What Build shows while it runs: each scenario red or green, the budget against its limits, the last checkpoint.
#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct BuildProgress {
    #[serde(default)]
    pub scenarios: Vec<ScenarioState>,
    pub budget: BuildBudget,
    #[serde(default)]
    pub last_checkpoint: Option<BuildCheckpoint>,
    /// Who builds each slice, from a machine that has the ui-designer helper (RFC 0013); absent from older ones.
    #[serde(default)]
    pub slices: Vec<SliceOwner>,
    /// The latest ui-designer helper, while one runs or after the last one ended.
    #[serde(default)]
    pub helper: Option<HelperRun>,
}

/// One slice and who builds it; `picked` are the shas the machine put on the branch from the helper's work.
#[derive(Deserialize, Clone, Debug)]
pub struct SliceOwner {
    pub slice: u64,
    pub owner: String,
    #[serde(default)]
    pub picked: Vec<String>,
}

/// Where the ui-designer helper stands: its slice, its state (kept a string, so a state this board does not know still loads) and its attempt.
#[derive(Deserialize, Clone, Debug)]
pub struct HelperRun {
    pub slice: u64,
    pub state: String,
    pub attempt: u64,
}

/// The first 8 characters of a task id: what cards and watch-tab labels show.
pub fn short_id(id: &str) -> &str {
    &id[..id.len().min(8)]
}

/// How many distinct colours a repo bar can take; `repo_colour_slot` picks one per repo name.
pub const REPO_COLOUR_SLOTS: usize = 6;

/// A stable slot for a repo name, so the same repo keeps its colour across restarts and
/// machines: a small hash, nothing more.
pub fn repo_colour_slot(name: &str) -> usize {
    let hash = name
        .bytes()
        .fold(5381u32, |h, b| h.wrapping_mul(33) ^ u32::from(b));
    (hash as usize) % REPO_COLOUR_SLOTS
}

impl Task {
    /// The repo's basename (`luna-tui` for `/Users/me/Developer/projects/luna-tui`), if any.
    pub fn repo_name(&self) -> Option<&str> {
        self.repo_path
            .as_deref()
            .and_then(|p| p.trim_end_matches('/').rsplit('/').next())
            .filter(|n| !n.is_empty())
    }

    pub fn short_id(&self) -> &str {
        short_id(&self.id)
    }

    /// `#42 ` when the task came from an issue, `⌁ ` when it came from a Slack message,
    /// `PLAT-123 ` when it came from a Jira issue, `notch LUNA-14 ` when Luna Notch sent it,
    /// else empty. The card shows it dim.
    pub fn issue_prefix(&self) -> String {
        if let Some(tag) = self.source.as_ref().and_then(TaskSource::notch_tag) {
            return format!("{tag} ");
        }
        match self.source.as_ref() {
            Some(TaskSource {
                number: Some(number),
                ..
            }) => format!("#{number} "),
            Some(TaskSource { kind, .. }) if kind == "slack" => "⌁ ".to_string(),
            Some(TaskSource {
                kind,
                key: Some(key),
                ..
            }) if kind == "jira" => format!("{key} "),
            _ => String::new(),
        }
    }

    /// The linked Jira issue's key, if any.
    pub fn jira_key(&self) -> Option<&str> {
        self.jira.as_ref().map(|j| j.key.as_str())
    }

    /// Any SLA clock past its target.
    pub fn overdue(&self) -> bool {
        self.sla.as_ref().is_some_and(TaskSla::any_overdue)
    }

    /// Waiting on you past the gate SLA: sorts first in its column.
    pub fn gate_overdue(&self) -> bool {
        self.sla.as_ref().is_some_and(TaskSla::gate_overdue)
    }

    pub fn stage_warn(&self) -> bool {
        self.sla.as_ref().is_some_and(TaskSla::stage_warn)
    }

    #[allow(dead_code)] // the card renders the prefix dim, so it builds from `issue_prefix`
    /// The title as a card reads it: issue number first when the task has one.
    /// The card's first line: the issue number when linked, a gear for a setup task, the title.
    pub fn card_label(&self) -> String {
        let setup = if self.route == "setup" { "⚙ " } else { "" };
        format!("{setup}{}{}", self.issue_prefix(), self.title)
    }

    pub fn column_index(&self) -> usize {
        COLUMNS.iter().position(|c| *c == self.column).unwrap_or(0)
    }

    pub fn look(&self) -> Look {
        self.look_at(now_secs())
    }

    /// `look()` with the clock passed in: a running stage silent past `STALE_SECS` is stale.
    pub fn look_at(&self, now: u64) -> Look {
        match self.state.as_str() {
            "escalated" => Look::Escalated,
            "paused_rate_limit" => Look::Paused,
            "draft" => Look::Draft,
            "closed" => Look::Done,
            "archived" => Look::Archived,
            "pr_watch" => Look::Watching,
            _ if self.waiting_on_you => Look::NeedsYou,
            _ if self.queued => Look::Queued,
            _ if self.running
                && unix_secs(&self.updated_at)
                    .is_some_and(|t| now.saturating_sub(t) > STALE_SECS) =>
            {
                Look::Stale
            }
            _ => Look::Working,
        }
    }

    /// The card's second line: `worked 4m · +142 −18 · tests 7/9`, the parts the task has.
    pub fn triad(&self) -> Option<String> {
        let parts: Vec<String> = [
            self.worked_ms
                .map(|ms| format!("worked {}", fmt_ms(Some(ms)))),
            self.diff.map(|d| format!("+{} −{}", d.added, d.removed)),
            self.tests
                .map(|t| format!("tests {}/{}", t.passed, t.total)),
        ]
        .into_iter()
        .flatten()
        .collect();
        if parts.is_empty() {
            None
        } else {
            Some(parts.join(" · "))
        }
    }

    /// What the task is doing, in words: the gate it waits at or the stage that runs.
    pub fn status_label(&self) -> String {
        let stage = match self.state.as_str() {
            "draft" => "intake".to_string(),
            "setup" => "setting up".to_string(),
            "awaiting_setup" => "approve setup".to_string(),
            "awaiting_answers" => "answer questions".to_string(),
            "awaiting_approval" => "approve plan".to_string(),
            "awaiting_test_check" => "check tests".to_string(),
            "awaiting_design" => "sign off design".to_string(),
            "awaiting_ship" if self.route == "review" => "post the verdict".to_string(),
            // Not a gate unless the machine says it waits on you: otherwise it is watching the PR.
            "awaiting_ship" if !self.waiting_on_you => "watching the PR".to_string(),
            "awaiting_ship" => "choose ship".to_string(),
            "shipping" => "opening PR".to_string(),
            "pr_watch" => "watching PR".to_string(),
            "reviewing_memory" if !self.waiting_on_you => "retro".to_string(),
            "reviewing_memory" => "review memory".to_string(),
            "escalated" => "escalated".to_string(),
            "paused_rate_limit" => "paused: usage limit".to_string(),
            "closed" => "closed".to_string(),
            "archived" => "archived".to_string(),
            "ci_watch" => "ci".to_string(),
            "test_design" => "test design".to_string(),
            other => other.to_string(),
        };
        if self.queued {
            format!("queued: {stage}")
        } else {
            stage
        }
    }
}

/// Triage's proposed plan, the part you can edit before approving. Slices aren't here:
/// they're shown for reference but edited only by triage itself.
#[derive(Debug, Default, Clone, PartialEq)]
pub struct PlanEdit {
    pub brief: String,
    pub criteria: Vec<String>,
    pub assumptions: Vec<String>,
}

/// An open `awaiting_approval` gate's requested plan, read for editing. Fields absent from
/// `requested` (an older run, or one with nothing to say) come back empty.
pub fn plan_edit_of(requested: &Value) -> PlanEdit {
    let strings = |value: &Value| -> Vec<String> {
        value
            .as_array()
            .map(|items| {
                items
                    .iter()
                    .filter_map(|i| i.as_str().map(str::to_string))
                    .collect()
            })
            .unwrap_or_default()
    };
    PlanEdit {
        brief: requested["brief"].as_str().unwrap_or_default().to_string(),
        criteria: strings(&requested["criteria"]),
        assumptions: strings(&requested["assumptions"]),
    }
}

pub fn plan_markdown(edit: &PlanEdit) -> String {
    let mut out = format!(
        "# Plan

## Brief

{}

## Criteria to build

",
        edit.brief
    );
    for item in &edit.criteria {
        out.push_str(&format!(
            "- {item}
"
        ));
    }
    out.push_str(
        "
## Assumptions

",
    );
    for item in &edit.assumptions {
        out.push_str(&format!(
            "- {item}
"
        ));
    }
    out
}

/// Parses `plan_markdown`.
pub fn parse_plan(markdown: &str) -> PlanEdit {
    #[derive(PartialEq)]
    enum Section {
        Other,
        Brief,
        Criteria,
        Assumptions,
    }

    let mut section = Section::Other;
    let mut edit = PlanEdit::default();
    let mut brief = Vec::new();

    for line in markdown.lines() {
        if let Some(heading) = line.strip_prefix("## ") {
            section = match heading.trim().to_ascii_lowercase().as_str() {
                "brief" => Section::Brief,
                "criteria to build" => Section::Criteria,
                "assumptions" => Section::Assumptions,
                _ => Section::Other,
            };
            continue;
        }
        if line.starts_with("# ") {
            continue;
        }
        let bullet = |line: &str| {
            let item = line.trim_start().trim_start_matches("- ").trim();
            item.to_string()
        };
        match section {
            Section::Brief => brief.push(line),
            Section::Criteria if !line.trim().is_empty() => edit.criteria.push(bullet(line)),
            Section::Assumptions if !line.trim().is_empty() => edit.assumptions.push(bullet(line)),
            _ => {}
        }
    }

    edit.brief = brief
        .join(
            "
",
        )
        .trim()
        .to_string();
    edit
}

/// test_design's cases as markdown you can edit: one `##` heading per criterion, one bullet
/// per case, its approach indented under it. Cases that prove no criterion sit under
/// `## (no criterion)`.
pub fn cases_markdown(cases: &[TestCase]) -> String {
    let mut out = String::from("# Test cases\n");
    let mut groups: Vec<(Option<&str>, Vec<&TestCase>)> = Vec::new();
    for case in cases {
        match groups
            .iter_mut()
            .find(|(c, _)| *c == case.criterion.as_deref())
        {
            Some((_, cases)) => cases.push(case),
            None => groups.push((case.criterion.as_deref(), vec![case])),
        }
    }
    for (criterion, cases) in groups {
        out.push_str(&format!(
            "\n## {}\n\n",
            criterion.unwrap_or("(no criterion)")
        ));
        for case in cases {
            out.push_str(&format!("- {}\n", case.title));
            for line in case.approach.lines().filter(|l| !l.trim().is_empty()) {
                out.push_str(&format!("  {}\n", line.trim()));
            }
        }
    }
    out
}

/// Parses `cases_markdown`. Verdicts are not part of the text, so every case comes back
/// without one.
pub fn parse_cases(markdown: &str) -> Vec<TestCase> {
    let mut cases: Vec<TestCase> = Vec::new();
    let mut criterion: Option<String> = None;
    for line in markdown.lines() {
        if let Some(heading) = line.strip_prefix("## ") {
            let heading = heading.trim();
            criterion =
                (!heading.is_empty() && heading != "(no criterion)").then(|| heading.to_string());
        } else if line.starts_with("# ") {
            continue;
        } else if let Some(title) = line.strip_prefix("- ").or_else(|| line.strip_prefix("* ")) {
            let title = title.trim();
            if !title.is_empty() {
                cases.push(TestCase {
                    title: title.to_string(),
                    criterion: criterion.clone(),
                    approach: String::new(),
                    result: None,
                });
            }
        } else if let Some(case) = cases.last_mut() {
            let text = line.trim();
            if !text.is_empty() {
                if !case.approach.is_empty() {
                    case.approach.push('\n');
                }
                case.approach.push_str(text);
            }
        }
    }
    cases
}

/// A ticket's editable text, as shown in `$EDITOR`.
#[derive(Debug, Default, PartialEq)]
pub struct TicketText {
    pub title: String,
    pub description: String,
    pub criteria: Vec<String>,
    pub repo_path: Option<String>,
}

/// The repo isn't part of this text: it's set only through the repo picker (`R`), never typed
/// freely, so a stray edit (or a careless `dd`) can't silently point a ticket at the wrong repo
/// or blank it out.
pub fn ticket_markdown(text: &TicketText) -> String {
    let mut out = format!(
        "# {}\n\n## Description\n\n{}\n\n## Acceptance criteria\n\n",
        text.title, text.description
    );
    for item in &text.criteria {
        out.push_str(&format!("- {item}\n"));
    }
    out
}

/// Parses `ticket_markdown`. A missing title keeps `fallback_title`. Never touches
/// `repo_path`: callers must carry that over from the ticket being edited.
pub fn parse_ticket(markdown: &str, fallback_title: &str) -> TicketText {
    #[derive(PartialEq)]
    enum Section {
        Other,
        Description,
        Criteria,
    }

    let mut section = Section::Other;
    let mut text = TicketText::default();
    let mut description = Vec::new();

    for line in markdown.lines() {
        if let Some(heading) = line.strip_prefix("## ") {
            section = match heading.trim().to_ascii_lowercase().as_str() {
                "description" => Section::Description,
                "acceptance criteria" => Section::Criteria,
                _ => Section::Other,
            };
        } else if text.title.is_empty()
            && section == Section::Other
            && let Some(title) = line.strip_prefix("# ")
        {
            text.title = title.trim().to_string();
        } else {
            match section {
                Section::Description => description.push(line),
                Section::Criteria => {
                    let item = line.trim_start().trim_start_matches("- ").trim();
                    let item = item
                        .trim_start_matches("[ ] ")
                        .trim_start_matches("[x] ")
                        .trim();
                    if !item.is_empty() {
                        text.criteria.push(item.to_string());
                    }
                }
                Section::Other => {}
            }
        }
    }

    if text.title.is_empty() {
        text.title = fallback_title.to_string();
    }
    text.description = description.join("\n").trim().to_string();
    text
}

/// Triage's questions, with its recommended answers ready to edit.
pub fn answers_markdown(task: &Task, questions: &[(String, String)]) -> String {
    let mut out = format!(
        "# Answers for #{} {}\n\nEdit the answer under each question, then save and quit.\n",
        task.short_id(),
        task.title
    );
    for (question, recommended) in questions {
        out.push_str(&format!("\n## Q: {question}\n\n{recommended}\n"));
    }
    out
}

/// Parses `answers_markdown` into (question, answer) pairs.
pub fn parse_answers(markdown: &str) -> Vec<(String, String)> {
    let mut answers: Vec<(String, String)> = Vec::new();
    for line in markdown.lines() {
        if let Some(question) = line.strip_prefix("## Q: ") {
            answers.push((question.trim().to_string(), String::new()));
        } else if let Some((_, answer)) = answers.last_mut() {
            answer.push_str(line);
            answer.push('\n');
        }
    }
    for (_, answer) in &mut answers {
        *answer = answer.trim().to_string();
    }
    answers
}

/// Questions triage asked, as (question, recommended answer).
pub fn questions_of(approval: &Approval) -> Vec<(String, String)> {
    approval.requested["questions"]
        .as_array()
        .map(|items| {
            items
                .iter()
                .filter_map(|q| {
                    Some((
                        q["question"].as_str()?.to_string(),
                        q["recommended"].as_str().unwrap_or_default().to_string(),
                    ))
                })
                .collect()
        })
        .unwrap_or_default()
}

/// What the question council settled before the person was asked: question, answer, confidence and the places it read.
pub fn settled_by_council_of(approval: &Approval) -> Vec<(String, String, f64, Vec<String>)> {
    approval.requested["settledByCouncil"]
        .as_array()
        .map(|items| {
            items
                .iter()
                .filter_map(|s| {
                    Some((
                        s["question"].as_str()?.to_string(),
                        s["answer"].as_str()?.to_string(),
                        s["confidence"].as_f64().unwrap_or_default(),
                        s["evidence"]
                            .as_array()
                            .map(|e| {
                                e.iter()
                                    .filter_map(|l| l.as_str().map(str::to_string))
                                    .collect()
                            })
                            .unwrap_or_default(),
                    ))
                })
                .collect()
        })
        .unwrap_or_default()
}

pub fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Unix seconds from an ISO-8601 UTC timestamp such as `2026-10-22T23:24:22.089Z`.
pub fn unix_secs(iso: &str) -> Option<u64> {
    let (date, time) = iso.split_once('T')?;
    let mut parts = date.split('-').map(|p| p.parse::<i64>().ok());
    let (year, month, day) = (parts.next()??, parts.next()??, parts.next()??);
    let mut clock = time.trim_end_matches('Z').split(':');
    let hour = clock.next()?.parse::<i64>().ok()?;
    let minute = clock.next()?.parse::<i64>().ok()?;
    let second = clock.next()?.split('.').next()?.parse::<i64>().ok()?;

    // Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
    let y = if month <= 2 { year - 1 } else { year };
    let era = (if y >= 0 { y } else { y - 399 }) / 400;
    let year_of_era = y - era * 400;
    let day_of_year = (153 * ((month + 9) % 12) + 2) / 5 + day - 1;
    let day_of_era = year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year;
    let days = era * 146_097 + day_of_era - 719_468;
    u64::try_from(days * 86_400 + hour * 3600 + minute * 60 + second).ok()
}

/// The ISO-8601 UTC timestamp for unix seconds: the inverse of `unix_secs`, for the times
/// the board sends (a snooze).
pub fn iso_of(secs: u64) -> String {
    let days = (secs / 86_400) as i64;
    let rem = secs % 86_400;
    // Civil date from days since 1970-01-01 (Howard Hinnant's algorithm).
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}.000Z",
        rem / 3600,
        (rem % 3600) / 60,
        rem % 60
    )
}

/// How long ago an ISO timestamp was, compact: `45s`, `12m`, `3h`, `2d`.
pub fn age(iso: &str, now: u64) -> String {
    let Some(since) = unix_secs(iso) else {
        return String::new();
    };
    age_secs(now.saturating_sub(since))
}

/// A span of seconds, compact: `45s`, `12m`, `3h`, `2d`.
pub fn age_secs(secs: u64) -> String {
    match secs {
        0..=59 => format!("{secs}s"),
        60..=3599 => format!("{}m", secs / 60),
        3600..=86_399 => format!("{}h", secs / 3600),
        _ => format!("{}d", secs / 86_400),
    }
}

/// The reports as the board reads them: only what the detail shows of Verify.
#[derive(Deserialize, Clone, Debug, Default)]
pub struct TaskReportsView {
    #[serde(default)]
    pub verify: Option<VerifyReportView>,
}

/// Verify's report: its findings (by level when shown) and the browser run by scenario.
#[derive(Deserialize, Clone, Debug, Default)]
pub struct VerifyReportView {
    #[serde(default)]
    pub findings: Vec<ReportFinding>,
    #[serde(default)]
    pub e2e: Option<ReportE2e>,
    /// The last browser run's design block (parity and accessibility), with the sign-off's waivers applied; absent without a design run.
    #[serde(default)]
    pub design: Option<serde_json::Value>,
}

#[derive(Deserialize, Clone, Debug, Default)]
pub struct ReportFinding {
    #[serde(default)]
    pub severity: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub path: String,
    #[serde(default)]
    pub line: i64,
    /// The plan criterion the finding is about, when the reviewer named one.
    #[serde(default)]
    pub criterion_ref: Option<String>,
    /// How it ended (fixed, kept, dismissed); open when absent.
    #[serde(default)]
    pub resolution: Option<serde_json::Value>,
}

impl ReportFinding {
    /// The level of the finding: the machine's own table (`bug` and `security` block, `test`, `perf` and `question` should be fixed, `nit` and its kin are nits), an unknown word reads as should_fix.
    pub fn level(&self) -> &'static str {
        match self.severity.trim().to_lowercase().as_str() {
            "bug" | "security" | "blocker" | "critical" | "high" | "major" | "error" => "blocker",
            "nit" | "low" | "minor" | "style" | "info" | "nitpick" | "suggestion" => "nit",
            _ => "should_fix",
        }
    }
}

#[derive(Deserialize, Clone, Debug, Default)]
pub struct ReportE2e {
    #[serde(default)]
    pub verdict: Option<String>,
    #[serde(default)]
    pub rows: Vec<ReportRow>,
}

/// One approved scenario in the browser run: how it went, what was seen, which artifacts.
#[derive(Deserialize, Clone, Debug, Default)]
pub struct ReportRow {
    #[serde(default)]
    pub scenario: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub result: String,
    #[serde(default)]
    pub seen: String,
    #[serde(default)]
    pub artifacts: Vec<String>,
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    #[test]
    fn a_run_with_null_cases_still_parses_so_the_ticket_detail_loads() {
        let run: StageRun = serde_json::from_str(
            r#"{"id":"r1","stage":"triage","attempt":1,"status":"passed","outcome":"pass","costUsd":0.5,"turns":20,"cases":null,"startedAt":"2026-10-28T01:43:39.559Z","endedAt":"2026-10-28T01:44:55.266Z"}"#,
        )
        .expect("null cases is an empty list");
        assert!(run.cases.is_empty());
    }

    #[test]
    fn an_approval_with_a_design_gate_reads_as_the_sign_off() {
        let a: Approval = serde_json::from_value(
            serde_json::json!({"requested": {"design": {"gate": {"fires": true}}}}),
        )
        .unwrap();
        assert_eq!(a.kind_or_guess(), "awaiting_design");
        let json = task_json("").replace(r#""state":"draft""#, r#""state":"awaiting_design""#);
        let task: Task = serde_json::from_str(&json).unwrap();
        assert_eq!(task.status_label(), "sign off design");
    }

    #[test]
    fn iso_timestamps_parse_to_unix_seconds() {
        assert_eq!(unix_secs("1970-01-01T00:00:00.000Z"), Some(0));
        assert_eq!(unix_secs("2026-10-22T23:24:22.089Z"), Some(1_792_711_462));
        assert_eq!(unix_secs("2024-02-29T12:00:00Z"), Some(1_709_208_000));
    }

    #[test]
    fn iso_of_is_the_inverse_of_unix_secs() {
        assert_eq!(iso_of(0), "1970-01-01T00:00:00.000Z");
        assert_eq!(iso_of(1_792_711_462), "2026-10-22T23:24:22.000Z");
        assert_eq!(iso_of(1_709_208_000), "2024-02-29T12:00:00.000Z");
        for secs in [951_782_400u64, 1_767_225_599, 1_893_456_000] {
            assert_eq!(unix_secs(&iso_of(secs)), Some(secs), "{secs}");
        }
    }

    pub(crate) fn task_json(source: &str) -> String {
        format!(
            r#"{{"id":"abcdef123456","title":"Login page","description":"","criteria":[],
            "repoPath":null,"branch":null,"worktreePath":null,"state":"draft","column":"Intake",
            "waitingOnYou":false,"running":false,"queued":false,
            "retries":{{"verify":0,"e2e":0,"ci":0,"total":0}},"resumeTo":null,"reason":null,
            "createdAt":"2026-10-22T23:24:22.089Z","updatedAt":"2026-10-22T23:24:22.089Z"{source}}}"#
        )
    }

    #[test]
    fn there_is_no_backlog_column_and_a_new_ticket_sits_in_intake() {
        assert_eq!(COLUMNS.len(), 8);
        assert_eq!(
            COLUMNS,
            [
                "Intake", "Triage", "Plan", "Build", "Verify", "Evidence", "Ship", "Done"
            ],
            "the diagram's seven stages, then Done"
        );
        assert_eq!(COLUMNS[0], "Intake");
        let task: Task = serde_json::from_str(&task_json("")).unwrap();
        assert_eq!(task.column_index(), 0);
        assert!(matches!(task.look(), Look::Draft));
        assert_eq!(task.status_label(), "intake");
    }

    #[test]
    fn an_archived_ticket_looks_archived_says_so_and_carries_its_reason() {
        let json = task_json("")
            .replace(r#""state":"draft""#, r#""state":"archived""#)
            .replace(
                r#""reason":null"#,
                r#""reason":"duplicate","archiveReason":"duplicate""#,
            );
        let task: Task = serde_json::from_str(&json).unwrap();
        assert!(matches!(task.look(), Look::Archived));
        assert_eq!(task.status_label(), "archived");
        assert_eq!(task.archive_reason.as_deref(), Some("duplicate"));
        let plain: Task = serde_json::from_str(&task_json("")).unwrap();
        assert_eq!(
            plain.archive_reason, None,
            "a machine from before archiving sends none"
        );
    }

    #[test]
    fn the_setup_gate_reads_as_approve_setup_and_a_task_without_a_route_is_a_feature() {
        let task: Task = serde_json::from_str(&task_json("")).unwrap();
        assert_eq!(task.route, "feature");
        let mut setup = task.clone();
        setup.state = "awaiting_setup".to_string();
        assert_eq!(setup.status_label(), "approve setup");
        setup.state = "setup".to_string();
        assert_eq!(setup.status_label(), "setting up");
    }

    #[test]
    fn a_stage_run_carries_its_cost_and_turns_and_the_detail_sums_the_spend() {
        let detail: TaskDetail = serde_json::from_str(&format!(
            r#"{{"task":{},"stageRuns":[
              {{"stage":"triage","attempt":1,"status":"passed","costUsd":0.42,"turns":18}},
              {{"stage":"implementing","attempt":1,"status":"running","costUsd":null,"turns":null}},
              {{"stage":"verifying","attempt":1,"status":"passed","costUsd":0.08,"turns":5}}],
              "approvals":[],"events":[]}}"#,
            task_json("")
        ))
        .unwrap();
        assert_eq!(detail.stage_runs[0].cost_usd, Some(0.42));
        assert_eq!(detail.stage_runs[0].turns, Some(18));
        assert_eq!(detail.stage_runs[1].cost_usd, None);
        assert_eq!(detail.spent_usd(), Some(0.5));
        let bare: StageRun =
            serde_json::from_str(r#"{"stage":"triage","attempt":1,"status":"passed"}"#).unwrap();
        assert_eq!(bare.cost_usd, None);
    }

    #[test]
    fn a_cards_cost_reads_as_spent_of_its_ceiling_or_exempt_and_is_plain_without_one() {
        let with = |budget: &str| -> Task {
            let extra = if budget.is_empty() {
                String::new()
            } else {
                format!(r#","budget":{budget}"#)
            };
            serde_json::from_str(&task_json(&extra)).unwrap()
        };
        assert_eq!(with("").cost_text(3.2), "$3.20");
        assert_eq!(
            with(r#"{"ceilingUsd":100,"exempt":false,"grantedUsd":0}"#).cost_text(3.2),
            "$3.20 of $100.00"
        );
        assert_eq!(
            with(r#"{"ceilingUsd":200,"exempt":false,"grantedUsd":100}"#).cost_text(103.2),
            "$103.20 of $200.00"
        );
        assert_eq!(
            with(r#"{"ceilingUsd":null,"exempt":true,"grantedUsd":0}"#).cost_text(3.2),
            "$3.20, exempt"
        );
        assert_eq!(
            with(r#"{"ceilingUsd":null,"exempt":false,"grantedUsd":0}"#).cost_text(3.2),
            "$3.20"
        );
    }

    #[test]
    fn the_spend_p90_marks_only_the_expensive_tickets_and_needs_a_few_to_compare() {
        let t = |spent: Option<f64>| -> Task {
            let mut task: Task = serde_json::from_str(&task_json("")).unwrap();
            task.spent_usd = spent;
            task
        };
        assert_eq!(spend_p90(&[t(Some(0.1)), t(Some(0.2))]), None);
        let tasks = [
            t(Some(0.1)),
            t(Some(0.2)),
            t(Some(0.3)),
            t(Some(5.0)),
            t(None),
        ];
        let p90 = spend_p90(&tasks).unwrap();
        assert!(
            tasks[3].spent_usd.unwrap() > p90 && tasks[2].spent_usd.unwrap() <= p90,
            "p90 {p90}"
        );
        assert_eq!(t(None).spent_usd, None);
    }

    #[test]
    fn a_task_names_its_repo_by_basename_and_gets_a_stable_colour_slot() {
        let mut task: Task = serde_json::from_str(&task_json("")).unwrap();
        assert_eq!(task.repo_name(), None);
        task.repo_path = Some("/Users/me/Developer/projects/luna-tui".into());
        assert_eq!(task.repo_name(), Some("luna-tui"));
        task.repo_path = Some("/r/notch/".into());
        assert_eq!(task.repo_name(), Some("notch"));
        assert_eq!(repo_colour_slot("luna-tui"), repo_colour_slot("luna-tui"));
        assert_ne!(repo_colour_slot("luna-tui"), repo_colour_slot("notch"));
        assert!(repo_colour_slot("anything") < REPO_COLOUR_SLOTS);
    }

    #[test]
    fn the_triad_reads_worked_diff_and_tests_and_only_the_parts_the_task_has() {
        let mut task: Task = serde_json::from_str(&task_json("")).unwrap();
        assert_eq!(task.triad(), None);
        task.worked_ms = Some(240_000.0);
        task.diff = Some(Diff {
            added: 142,
            removed: 18,
        });
        task.tests = Some(Tests {
            passed: 7,
            total: 9,
        });
        assert_eq!(
            task.triad().as_deref(),
            Some("worked 4m · +142 −18 · tests 7/9")
        );
        task.diff = None;
        assert_eq!(task.triad().as_deref(), Some("worked 4m · tests 7/9"));
        let full: Task = serde_json::from_str(&task_json(
            r#","workedMs":1500,"diff":{"added":1,"removed":0},"tests":{"passed":1,"total":1}"#,
        ))
        .unwrap();
        assert_eq!(
            full.triad().as_deref(),
            Some("worked 1.5s · +1 −0 · tests 1/1")
        );
    }

    #[test]
    fn a_running_task_nobody_has_touched_for_twenty_minutes_looks_stale() {
        let mut task: Task = serde_json::from_str(&task_json("")).unwrap();
        task.state = "implementing".into();
        task.running = true;
        let updated = unix_secs(&task.updated_at).unwrap();
        assert!(matches!(task.look_at(updated + 60), Look::Working));
        assert!(matches!(
            task.look_at(updated + STALE_SECS + 1),
            Look::Stale
        ));
        task.running = false;
        task.queued = true;
        assert!(
            matches!(task.look_at(updated + STALE_SECS + 1), Look::Queued),
            "a queued task is waiting, not stale"
        );
        assert!(
            Look::Stale < Look::Working,
            "stale sorts before working: it needs a look"
        );
    }

    #[test]
    fn a_card_watching_its_pr_reads_as_idle_in_ship_never_working_or_stale() {
        let mut task: Task = serde_json::from_str(&task_json("")).unwrap();
        task.state = "pr_watch".into();
        let updated = unix_secs(&task.updated_at).unwrap();
        assert!(matches!(task.look_at(updated + 60), Look::Watching));
        assert!(
            matches!(task.look_at(updated + STALE_SECS * 100), Look::Watching),
            "days of waiting for a merge are not stale"
        );
        assert_eq!(task.status_label(), "watching PR");
    }

    #[test]
    fn health_carries_the_pool_and_an_older_machine_s_slots_still_load() {
        let health: Health =
            serde_json::from_str(r#"{"ok":true,"slots":{"max":4,"active":1,"draining":true}}"#)
                .unwrap();
        assert!(health.ok);
        assert_eq!(
            (health.slots.max, health.slots.active, health.slots.draining),
            (4, 1, true)
        );
        let old: Slots = serde_json::from_str(r#"{"max":2,"active":0}"#).unwrap();
        assert!(!old.draining);
        let bare: Health = serde_json::from_str(r#"{"ok":true}"#).unwrap();
        assert_eq!(bare.slots.max, 0);
    }

    #[test]
    fn task_with_a_github_source_deserialises() {
        let json = task_json(
            r#","source":{"kind":"github","repo":"acme/app","number":42,"url":"https://github.com/acme/app/issues/42"}"#,
        );
        let task: Task = serde_json::from_str(&json).unwrap();
        let source = task.source.expect("source present");
        assert_eq!(source.number, Some(42));
        assert_eq!(source.repo.as_deref(), Some("acme/app"));
        assert_eq!(
            source.url.as_deref(),
            Some("https://github.com/acme/app/issues/42")
        );
        assert_eq!(source.link(), Some("https://github.com/acme/app/issues/42"));
        assert_eq!(
            source.detail_line(),
            "GitHub     acme/app#42 · https://github.com/acme/app/issues/42"
        );
    }

    #[test]
    fn task_with_a_slack_source_deserialises_and_wears_the_slack_glyph() {
        let json = task_json(
            r##","source":{"kind":"slack","channel":"#payments-oncall","ts":"1730112345.0001","permalink":"https://acme.slack.com/archives/C0123/p1730112345000100"}"##,
        );
        let task: Task = serde_json::from_str(&json).unwrap();
        let source = task.source.clone().expect("source present");
        assert_eq!(source.kind, "slack");
        assert!(source.repo.is_none() && source.number.is_none() && source.url.is_none());
        assert_eq!(source.channel.as_deref(), Some("#payments-oncall"));
        assert_eq!(
            source.link(),
            Some("https://acme.slack.com/archives/C0123/p1730112345000100")
        );
        assert!(
            source
                .detail_line()
                .starts_with("Slack      #payments-oncall · https://")
        );
        assert_eq!(task.card_label(), "⌁ Login page");
    }

    #[test]
    fn task_with_a_jira_source_deserialises_and_wears_the_key() {
        let json = task_json(
            r#","source":{"kind":"jira","key":"PLAT-123","url":"https://acme.atlassian.net/browse/PLAT-123","issueType":"Story"}"#,
        );
        let task: Task = serde_json::from_str(&json).unwrap();
        let source = task.source.clone().expect("source present");
        assert_eq!(source.kind, "jira");
        assert_eq!(source.key.as_deref(), Some("PLAT-123"));
        assert_eq!(source.issue_type.as_deref(), Some("Story"));
        assert_eq!(
            source.link(),
            Some("https://acme.atlassian.net/browse/PLAT-123")
        );
        assert_eq!(
            source.detail_line(),
            "Jira       PLAT-123 · https://acme.atlassian.net/browse/PLAT-123"
        );
        assert_eq!(task.issue_prefix(), "PLAT-123 ");
        assert_eq!(task.card_label(), "PLAT-123 Login page");
    }

    #[test]
    fn task_from_luna_notch_wears_notch_and_its_ref() {
        let task: Task = serde_json::from_str(&task_json(
            r#","source":{"kind":"notch","ref":"LUNA-14","id":"wo_1","jiraKey":"PLAT-9"}"#,
        ))
        .unwrap();
        let source = task.source.clone().expect("source present");
        assert_eq!(source.notch_tag().as_deref(), Some("notch LUNA-14"));
        assert_eq!(source.detail_line(), "Luna Notch LUNA-14 · PLAT-9");
        assert_eq!(task.issue_prefix(), "notch LUNA-14 ");
        let bare: Task = serde_json::from_str(&task_json(r#","source":{"kind":"notch"}"#)).unwrap();
        assert_eq!(
            bare.issue_prefix(),
            "notch ",
            "a notch source without its ref still loads and says notch"
        );
        assert_eq!(bare.source.unwrap().detail_line(), "Luna Notch ?");
    }

    /// A task linked to PLAT-123, waiting at the plan gate 40 minutes past its hour, its stage
    /// clock warning, a cycle clock and the issue's own due date two days out.
    pub(crate) fn jira_task_json() -> String {
        task_json(
            r#","jira":{"key":"PLAT-123","url":"https://acme.atlassian.net/browse/PLAT-123","issueType":"Story","status":"In Progress",
              "priority":"High","dueAt":"2026-10-30T17:00:00Z","syncedAt":"2026-10-28T09:00:00Z",
              "blocked":{"wanted":"In Review","current":"Blocked","why":"transition not allowed","at":"2026-10-28T08:00:00Z"}},
            "sla":{"gate":{"dueAt":"2026-10-28T09:20:00Z","overdue":true,"targetSecs":3600,"since":"2026-10-28T08:20:00Z","state":"awaiting_approval"},
                   "stage":{"dueAt":"2026-10-28T13:00:00Z","overdue":false,"targetSecs":14400,"stage":"implementing","warn":true},
                   "cycle":{"dueAt":"2026-10-31T00:00:00Z","overdue":false,"targetSecs":259200},
                   "jiraDue":{"dueAt":"2026-10-30T17:00:00Z","overdue":false,"targetSecs":0}}"#,
        )
    }

    #[test]
    fn a_task_carries_its_jira_link_and_sla_clocks_and_an_older_machine_leaves_them_out() {
        let task: Task = serde_json::from_str(&jira_task_json()).unwrap();
        let now = unix_secs("2026-10-28T10:00:00Z").unwrap();
        let jira = task.jira.clone().expect("linked");
        assert_eq!(jira.key, "PLAT-123");
        assert_eq!(jira.status.as_deref(), Some("In Progress"));
        assert_eq!(jira.summary(now), "PLAT-123 · In Progress · due Fri · High");
        assert_eq!(
            jira.blocked.as_ref().unwrap().line(),
            "no transition to \"In Review\" from \"Blocked\" — transition not allowed"
        );
        assert_eq!(task.jira_key(), Some("PLAT-123"));

        let sla = task.sla.clone().expect("clocks");
        assert!(sla.gate_overdue() && task.gate_overdue() && task.overdue());
        assert!(sla.stage_warn() && task.stage_warn());
        assert!(!sla.stage_overdue());
        let parts = sla.parts(now);
        assert_eq!(parts[0], ("gate overdue 40m".to_string(), Tone::Over));
        assert_eq!(
            parts[1],
            ("stage implementing 1h of 4h".to_string(), Tone::Warn)
        );
        assert_eq!(parts[2], ("cycle 10h of 3d".to_string(), Tone::Plain));
        assert_eq!(parts[3], ("jira due Fri".to_string(), Tone::Plain));

        let sparse: Task = serde_json::from_str(&task_json(
            r#","jira":null,"sla":{"gate":null,"stage":null,"cycle":null,"jiraDue":null}"#,
        ))
        .unwrap();
        assert!(
            sparse.jira.is_none() && !sparse.overdue() && sparse.sla.unwrap().parts(now).is_empty()
        );
        let old: Task = serde_json::from_str(&task_json("")).unwrap();
        assert!(old.jira.is_none() && old.sla.is_none());
        let bare: JiraLink = serde_json::from_str(r#"{"key":"X-1","url":"u"}"#).unwrap();
        assert_eq!(bare.summary(now), "X-1");
        assert_eq!(
            JiraBlocked {
                wanted: "Done".into(),
                current: None,
                why: String::new(),
                at: String::new()
            }
            .line(),
            "no transition to \"Done\" from \"?\""
        );
    }

    #[test]
    fn a_due_date_reads_as_today_tomorrow_a_weekday_or_a_date() {
        let now = unix_secs("2026-10-28T10:00:00Z").unwrap(); // a Wednesday
        assert_eq!(due_day("2026-10-28T23:00:00Z", now), "today");
        assert_eq!(due_day("2026-10-29T01:00:00Z", now), "tomorrow");
        assert_eq!(due_day("2026-10-30T17:00:00Z", now), "Fri");
        assert_eq!(due_day("2026-11-03T17:00:00Z", now), "Tue");
        assert_eq!(due_day("2026-11-04T17:00:00Z", now), "11-04");
        assert_eq!(
            due_day("2026-10-20T17:00:00Z", now),
            "10-20",
            "a past date is a date"
        );
        assert_eq!(due_day("garbage", now), "garbage");
    }

    #[test]
    fn jira_search_hits_and_the_status_deserialise_with_their_nulls() {
        let hits: Vec<JiraIssueHit> = serde_json::from_str(r#"[{"key":"PLAT-123","summary":"Login page","status":"In Progress","issueType":null,"url":"u"}]"#).unwrap();
        assert_eq!(hits[0].key, "PLAT-123");
        assert_eq!(hits[0].status.as_deref(), Some("In Progress"));
        let status: JiraStatus = serde_json::from_str(r#"{"configured":true,"site":"https://acme.atlassian.net","tokenExpiresAt":null,"error":null}"#).unwrap();
        assert!(status.configured && status.error.is_none());
        let off: JiraStatus = serde_json::from_str(
            r#"{"configured":false,"site":null,"tokenExpiresAt":null,"error":"no token"}"#,
        )
        .unwrap();
        assert_eq!(off.error.as_deref(), Some("no token"));
    }

    #[test]
    fn task_without_a_source_deserialises_as_none() {
        let task: Task = serde_json::from_str(&task_json("")).unwrap();
        assert!(task.source.is_none());
    }

    #[test]
    fn task_with_an_unknown_source_kind_still_deserialises() {
        let json =
            task_json(r#","source":{"kind":"linear","repo":"ENG","number":7,"url":"https://x/7"}"#);
        let task: Task = serde_json::from_str(&json).unwrap();
        assert_eq!(task.source.unwrap().kind, "linear");
    }

    #[test]
    fn a_slack_snapshot_deserialises_with_every_field_and_its_nulls() {
        let snapshot: SlackSnapshot = crate::slack::fixtures::snapshot();
        assert_eq!(snapshot.items.len(), 3);
        assert_eq!(snapshot.watches.len(), 2);
        assert_eq!(snapshot.socket, "connected");
        assert_eq!(
            (
                snapshot.sla_for(Some("P0")),
                snapshot.sla_for(Some("P2")),
                snapshot.sla_for(Some("P9")),
                snapshot.sla_for(None)
            ),
            (600, 3600, 0, 0)
        );
        assert_eq!(sla_targets(&snapshot.sla), "10m/30m/1h/1h");
        assert_eq!(
            snapshot.items[0].due_at.as_deref(),
            Some("2026-10-28T09:58:00.000Z")
        );
        assert!(
            !snapshot.items[0].overdue
                && snapshot.items[2].overdue
                && snapshot.items[1].due_at.is_none()
        );
        assert_eq!(snapshot.me.as_ref().map(|m| m.name.as_str()), Some("higor"));
        assert_eq!(
            snapshot.polled_at.as_deref(),
            Some("2026-10-28T10:00:00.000Z")
        );
        let item = &snapshot.items[0];
        assert_eq!(item.id, "C0123:1730112345.0001");
        assert_eq!(item.channel_label(), "#payments-oncall");
        assert_eq!(item.author.name, "marta");
        assert_eq!(item.thread_ts.as_deref(), Some("1730112000.0001"));
        assert_eq!(item.context.len(), 2);
        assert_eq!(item.context[1].user.name, "joão");
        assert_eq!(item.matched, vec!["me".to_string()]);
        assert_eq!((item.count, item.replies), (1, 3));
        assert!(
            item.done_at.is_none() && item.snoozed_until.is_none() && item.reopened_at.is_none()
        );
        assert_eq!(item.priority(), Some("P0"));
        assert_eq!(item.priority_rank(), 0);
        assert!(item.urgent());
        assert_eq!(item.summary(), "approve rollback");
        assert_eq!(
            item.split_enum(),
            Some(crate::slack::SlackSplit::NeedsReply)
        );
        let triage = item.triage.as_ref().unwrap();
        assert_eq!(triage.refs[0].reference, "acme/app#212");
        assert!(triage.deadline.is_none() && triage.expects_reply && !triage.overridden);
        assert_eq!(
            item.linked
                .pr
                .as_ref()
                .map(|p| (p.number, p.split.as_str())),
            Some((212, "ci_failed"))
        );
        assert!(item.task_id().is_none());
        let untriaged: SlackItem = serde_json::from_str(&crate::slack::fixtures::item_json(
            "x",
            "fyi",
            None,
            "2026-10-28T07:00:00Z",
        ))
        .unwrap();
        assert!(untriaged.triage.is_none() && !untriaged.urgent());
        assert_eq!(untriaged.priority_rank(), 4);
        assert!(
            untriaged.summary().starts_with("@higor checkout"),
            "the text stands in for the summary"
        );
        let watch = &snapshot.watches[1];
        assert!(watch.builtin && watch.enabled);
        assert_eq!(watch.priority.as_deref(), Some("P2"));
        assert!(snapshot.watches[0].priority.is_none());

        let sparse: SlackSnapshot = serde_json::from_str(r#"{"items":[],"watches":[],"me":null,"polledAt":null,"error":"no token","socket":"off"}"#).unwrap();
        assert_eq!(sparse.error.as_deref(), Some("no token"));
        assert_eq!(sparse.socket, "off");
        assert!(
            sparse.sla.is_empty(),
            "a machine from before the SLA sends none"
        );
        assert_eq!(sla_targets(&sparse.sla), "–/–/–/–");
        let metrics: SlackMetrics = serde_json::from_str(
            r#"{"since":"2026-10-21T00:00:00.000Z","items":{"P0":1,"P1":4,"P2":10,"P3":20},"replied":{"P0":1,"P1":3,"P2":2,"P3":0},
            "withinHour":3,"withinSla":{"P0":1,"P1":2,"P2":0,"P3":0},"sla":{"P0":600,"P1":1800,"P2":3600,"P3":3600},
            "timeToReply":{"P0":{"median":600,"p90":600},"P1":{"median":3600,"p90":7200},"P2":{"median":null,"p90":null},"P3":{"median":null,"p90":null}},
            "byDay":[{"day":"2026-10-27","items":5,"replied":2}]}"#,
        )
        .unwrap();
        assert_eq!(metrics.total_items(), 35);
        assert_eq!(metrics.total_replied(), 6);
        assert_eq!(metrics.within_hour_rate(), Some(0.5));
        assert_eq!(metrics.time_to_reply["P1"].median, Some(3600.0));
        assert_eq!(metrics.within_sla_of("P0"), (1, Some(1.0)));
        assert_eq!(
            metrics
                .within_sla_of("P1")
                .1
                .map(|s| (s * 100.0).round() as u64),
            Some(67)
        );
        assert_eq!(
            metrics.within_sla_of("P3"),
            (0, None),
            "nothing replied, no share"
        );
        assert_eq!(metrics.sla["P1"], 1800);
    }

    #[test]
    fn card_label_prefixes_the_issue_number_only_when_linked() {
        let linked: Task = serde_json::from_str(&task_json(
            r#","source":{"kind":"github","repo":"acme/app","number":42,"url":"u"}"#,
        ))
        .unwrap();
        let plain: Task = serde_json::from_str(&task_json("")).unwrap();
        assert_eq!(linked.card_label(), "#42 Login page");
        assert_eq!(plain.card_label(), "Login page");
        let setup: Task = serde_json::from_str(&task_json(r#","route":"setup""#)).unwrap();
        assert_eq!(
            setup.card_label(),
            "⚙ Login page",
            "a setup task reads apart on the board"
        );
    }

    #[test]
    fn plan_edit_of_reads_brief_criteria_and_assumptions_from_requested() {
        let requested: Value = serde_json::json!({
            "brief": "Build the exporter",
            "criteria": ["c1", "c2"],
            "assumptions": ["a1"],
            "slices": [{"title": "s"}],
        });
        assert_eq!(
            plan_edit_of(&requested),
            PlanEdit {
                brief: "Build the exporter".into(),
                criteria: vec!["c1".into(), "c2".into()],
                assumptions: vec!["a1".into()]
            }
        );
        assert_eq!(plan_edit_of(&Value::Null), PlanEdit::default());
    }

    #[test]
    fn plan_edit_round_trips() {
        let edit = PlanEdit {
            brief: "Build the exporter".into(),
            criteria: vec!["handles a/b & c".into(), "exports UTF-8".into()],
            assumptions: vec!["CSV only for now".into()],
        };
        let markdown = plan_markdown(&edit);
        assert_eq!(parse_plan(&markdown), edit);
    }

    #[test]
    fn plan_edit_with_no_assumptions_round_trips() {
        let edit = PlanEdit {
            brief: "b".into(),
            criteria: vec!["c".into()],
            assumptions: vec![],
        };
        assert_eq!(parse_plan(&plan_markdown(&edit)), edit);
    }

    #[test]
    fn cases_round_trip_through_their_markdown_grouped_by_criterion() {
        let cases = vec![
            TestCase {
                title: "rejects a bad password".into(),
                criterion: Some("handles a/b & c".into()),
                approach: "run the suite".into(),
                result: Some(true),
            },
            TestCase {
                title: "escapes a quoted comma".into(),
                criterion: Some("handles a/b & c".into()),
                approach: "read the output; \"a,b\" stays one cell".into(),
                result: None,
            },
            TestCase {
                title: "writes EF BB BF first".into(),
                criterion: Some("exports UTF-8".into()),
                approach: "hexdump the first 3 bytes".into(),
                result: None,
            },
            TestCase {
                title: "an orphan".into(),
                criterion: None,
                approach: String::new(),
                result: None,
            },
        ];
        let markdown = cases_markdown(&cases);
        assert!(markdown.starts_with("# Test cases\n\n## handles a/b & c\n\n- rejects a bad password\n  run the suite\n- escapes a quoted comma\n"), "{markdown}");
        assert!(
            markdown.contains("\n## (no criterion)\n\n- an orphan\n"),
            "{markdown}"
        );
        let expected: Vec<TestCase> = cases
            .iter()
            .cloned()
            .map(|c| TestCase { result: None, ..c })
            .collect();
        assert_eq!(parse_cases(&markdown), expected);
        assert_eq!(
            parse_cases("## c\n- t\n  line one\n  line two\n")[0].approach,
            "line one\nline two",
            "a multi-line approach keeps its lines"
        );
        let steps = vec![TestCase {
            title: "t".into(),
            criterion: None,
            approach: "step one\nstep two".into(),
            result: None,
        }];
        assert_eq!(
            parse_cases(&cases_markdown(&steps)),
            steps,
            "and round-trips"
        );
        assert!(parse_cases("# nothing\n").is_empty());
    }

    #[test]
    fn ticket_text_round_trips() {
        let text = TicketText {
            title: "Format prices".into(),
            description: "Always show cents.".into(),
            criteria: vec!["1050 shows $10.50".into()],
            repo_path: Some("/repo".into()),
        };
        let markdown = ticket_markdown(&text);
        // The repo isn't in the markdown: it's set only through the repo picker, never by
        // editing this text, so it never round-trips through it.
        let expected = TicketText {
            repo_path: None,
            ..text
        };
        assert_eq!(parse_ticket(&markdown, "x"), expected);
    }

    pub(crate) const METRICS_JSON: &str = r#"{
      "since":"2026-10-16T00:00:00.000Z","until":"2026-10-23T00:00:00.000Z",
      "tasks":{"created":9,"closed":6,"open":3,"waitingOnYou":1,"running":1,"queued":0},
      "cycleTimeMs":{"task":{"median":5400000,"p90":null},
        "perStage":{"verifying":{"median":90000,"p90":120000,"runs":7},
                    "implementing":{"median":null,"p90":null,"runs":0}}},
      "firstPassRate":{"verifying":0.83,"ci_watch":null,"implementing":0.5},
      "escalations":{"rate":0.25,"topReasons":[{"reason":"no tests","count":2}]},
      "retries":{"perTask":{"median":1,"p90":3},"byLoop":{"verify":2,"e2e":0,"ci":1}},
      "cost":{"totalUsd":12.5,"perTaskUsd":{"median":1.234,"p90":null},"byStage":{"verifying":2.5}},
      "queue":{"depth":2,"slots":{"max":4,"active":1},"utilisation":null},
      "gates":{"withinSla":0.75,"answered":8,"waitMs":{"awaiting_approval":{"median":1800000,"p90":5400000},"awaiting_ship":{"median":null,"p90":null}}},
      "futureKey":{"anything":true}
    }"#;

    #[test]
    fn metrics_deserialise_with_nulls_and_unknown_keys() {
        let m: Metrics = serde_json::from_str(METRICS_JSON).unwrap();
        assert_eq!(m.tasks.closed, 6);
        assert_eq!(m.cycle_time_ms.task.median, Some(5_400_000.0));
        assert_eq!(m.cycle_time_ms.task.p90, None);
        assert_eq!(m.cycle_time_ms.per_stage["verifying"].runs, 7);
        assert_eq!(m.first_pass_rate.ci_watch, None);
        assert_eq!(m.escalations.top_reasons[0].reason, "no tests");
        assert_eq!(m.cost.by_stage["verifying"], 2.5);
        assert_eq!(m.queue.slots.max, 4);
        assert_eq!(m.queue.utilisation, None);
        assert_eq!(m.gates.answered, 8);
        assert_eq!(m.gates.within_sla, Some(0.75));
        assert_eq!(
            m.gates.wait_ms["awaiting_approval"].median,
            Some(1_800_000.0)
        );
        let old: Metrics = serde_json::from_str(&METRICS_JSON.replace(r#""gates":{"withinSla":0.75,"answered":8,"waitMs":{"awaiting_approval":{"median":1800000,"p90":5400000},"awaiting_ship":{"median":null,"p90":null}}},"#, "")).unwrap();
        assert_eq!(
            old.gates.answered, 0,
            "a machine without the gate SLA still loads"
        );
        assert!(
            old.by_engine.is_none(),
            "a machine without groupBy=engine still loads"
        );
    }

    #[test]
    fn flow_metrics_parse_with_their_counts_and_a_machine_without_them_still_loads() {
        let with_flow = METRICS_JSON.replacen(
            r#"{"#,
            r#"{"flow":{"planCycleMs":{"median":1200000,"p90":1680000,"n":2},"coverageRounds":{"value":1.5,"n":2},"buildRuns":{"value":null,"n":0},"leadTimeMs":{"median":null,"p90":null,"n":0},"mergesPerWeek":{"value":2,"n":2},"changeFailureRate":{"value":null,"n":0,"reason":"nothing records a failed change yet"},"timeToRestoreMs":{"value":null,"n":0,"reason":"nothing records a failed change yet"}},"#,
            1,
        );
        let m: Metrics = serde_json::from_str(&with_flow).unwrap();
        let flow = m.flow.expect("flow");
        assert_eq!(flow.plan_cycle_ms.median, Some(1_200_000.0));
        assert_eq!(flow.plan_cycle_ms.n, 2);
        assert_eq!(flow.coverage_rounds.value, Some(1.5));
        assert_eq!(flow.build_runs.value, None);
        assert_eq!(
            flow.change_failure_rate.reason.as_deref(),
            Some("nothing records a failed change yet")
        );
        let old: Metrics = serde_json::from_str(METRICS_JSON).unwrap();
        assert!(old.flow.is_none());
    }

    #[test]
    fn engine_rows_and_month_caps_deserialise_and_a_machine_without_them_still_loads() {
        let m: Metrics = serde_json::from_str(&super::engine_tests::metrics_json(true)).unwrap();
        let rows = m.by_engine.unwrap();
        assert_eq!(
            (
                rows[0].name(),
                rows[0].stage_runs,
                rows[0].rate_limited,
                rows[0].cost_usd
            ),
            ("claude:opus", 12, 2, 4.2)
        );
        assert_eq!((rows[1].name(), rows[1].mean_turns), ("(none)", None));
        let engines: Vec<EngineInfo> = serde_json::from_str(
            r#"[{"id":"a","available":false,"spentThisMonthUsd":20,"budgetUsd":20},{"id":"b","available":true,"spentThisMonthUsd":3.1,"budgetUsd":null},{"id":"c","available":true}]"#,
        )
        .unwrap();
        assert_eq!(
            (engines[0].month_line().as_deref(), engines[0].at_cap()),
            (Some("$20.00 / $20.00"), true)
        );
        assert_eq!(
            (engines[1].month_line().as_deref(), engines[1].at_cap()),
            (Some("$3.10 / no cap"), false)
        );
        assert_eq!(
            (engines[2].month_line(), engines[2].at_cap()),
            (None, false),
            "a machine before caps"
        );
    }

    #[test]
    fn fmt_ms_picks_a_readable_unit() {
        assert_eq!(fmt_ms(Some(1200.0)), "1.2s");
        assert_eq!(fmt_ms(Some(90_000.0)), "1.5m");
        assert_eq!(fmt_ms(Some(5_400_000.0)), "1.5h");
        assert_eq!(fmt_ms(Some(2_040_000.0)), "34m");
        assert_eq!(fmt_ms(Some(12_000.0)), "12s");
        assert_eq!(fmt_ms(Some(450.0)), "450ms");
        assert_eq!(fmt_ms(None), "–");
    }

    #[test]
    fn fmt_pct_and_fmt_usd() {
        assert_eq!(fmt_pct(Some(0.83)), "83%");
        assert_eq!(fmt_pct(Some(1.0)), "100%");
        assert_eq!(fmt_pct(None), "–");
        assert_eq!(fmt_usd(Some(1.234)), "$1.23");
        assert_eq!(fmt_usd(Some(0.0)), "$0.00");
        assert_eq!(fmt_usd(None), "–");
    }
}

#[cfg(test)]
mod pr_tests {
    use super::*;

    #[test]
    fn a_github_prs_event_carries_the_snapshot_and_unknown_fields_are_ignored() {
        let json = r#"{"type":"github.prs","snapshot":{"polledAt":"2026-10-27T10:00:00Z","error":null,"prs":[
            {"repo":"o/a","number":12,"title":"Export CSV","url":"https://github.com/o/a/pull/12","author":"them",
             "mine":false,"reviewRequested":true,"isDraft":false,"headRef":"feat/export","baseRef":"main","fromFork":false,
             "reviewDecision":"APPROVED","mergeable":"MERGEABLE","checks":{"state":"failure","passed":1,"total":2,
             "failed":[{"name":"lint","state":"FAILURE","url":null}]},"unresolvedThreads":2,"split":"review_requested",
             "localPath":null,"task":{"id":"t1","state":"reviewing","route":"review"},"updatedAt":"2026-10-27T09:00:00Z","extra":1}]}}"#;
        let message: StreamMessage = serde_json::from_str(json).unwrap();
        let StreamMessage::Prs { snapshot } = message else {
            panic!("not a prs message")
        };
        assert_eq!(snapshot.polled_at.as_deref(), Some("2026-10-27T10:00:00Z"));
        let pr = &snapshot.prs[0];
        assert_eq!(pr.key(), "o/a#12");
        assert_eq!(
            pr.split_enum(),
            Some(crate::pulls::PrSplit::ReviewRequested)
        );
        assert_eq!(pr.checks.failed[0].name, "lint");
        assert_eq!(pr.task.as_ref().map(|t| t.route.as_str()), Some("review"));
        assert_eq!(pr.checks_label(), "✗ lint");
        assert_eq!(pr.review_label(), "approved");
    }

    #[test]
    fn a_snapshot_carries_the_clones_and_an_older_machine_sends_none() {
        let with: PrSnapshot = serde_json::from_str(
            r#"{"prs":[],"polledAt":null,"error":null,"clones":[
            {"repo":"o/a","dest":"/code/a","state":"failed","startedAt":"2026-11-12T10:00:00.000Z","finishedAt":"2026-11-12T10:01:00.000Z",
             "error":"Cloning into 'a'...\nfatal: repository not found\n"},
            {"repo":"o/b","dest":"/code/b","state":"cloning","startedAt":"2026-11-12T10:00:00.000Z","finishedAt":null,"error":null}]}"#,
        )
        .unwrap();
        assert_eq!(with.clones.len(), 2);
        assert!(with.clones[0].is_failed());
        assert_eq!(with.clones[0].error_line(), "fatal: repository not found");
        assert!(with.clones[1].is_cloning());
        assert_eq!(with.clones[1].finished_at, None);
        let without: PrSnapshot =
            serde_json::from_str(r#"{"prs":[],"polledAt":null,"error":null}"#).unwrap();
        assert!(without.clones.is_empty());
    }

    #[test]
    fn the_checks_and_review_labels_read_at_a_glance() {
        let mut pr: PullRequest = serde_json::from_str(r#"{"repo":"o/a","number":1,"title":"t","url":"u","author":"me","mine":true,
            "reviewRequested":false,"isDraft":true,"headRef":"h","baseRef":"main","fromFork":false,"reviewDecision":null,
            "mergeable":"UNKNOWN","checks":{"state":"pending","passed":2,"total":3,"failed":[]},"unresolvedThreads":0,
            "split":"mine","localPath":"/r/a","task":null,"updatedAt":"2026-10-27T09:00:00Z"}"#).unwrap();
        assert_eq!(pr.checks_label(), "◐ 2/3");
        assert_eq!(pr.review_label(), "draft");
        pr.checks.state = "success".into();
        pr.is_draft = false;
        pr.review_decision = Some("CHANGES_REQUESTED".into());
        assert_eq!(pr.checks_label(), "✓ 2/3");
        assert_eq!(pr.review_label(), "changes requested");
        pr.checks.state = "none".into();
        pr.review_decision = None;
        assert_eq!(pr.checks_label(), "no checks");
        assert_eq!(pr.review_label(), "no review");
        assert_eq!(PrAction::CiFix.wire(), "ci_fix");
    }
}

#[cfg(test)]
mod detail_tests {
    use super::*;

    const TASK: &str = r#"{"id":"abcdef123456","title":"Add CSV export","description":"","criteria":["handles a/b & c","declares charset in header"],
        "repoPath":"/r/app","branch":"task/abcdef12","worktreePath":"/w","state":"implementing","column":"Build",
        "waitingOnYou":false,"running":true,"queued":false,
        "retries":{"verify":1,"e2e":0,"ci":0,"total":2},"resumeTo":null,"reason":null,
        "createdAt":"2026-10-22T23:24:22.089Z","updatedAt":"2026-10-22T23:24:22.089Z"}"#;

    #[test]
    fn a_task_detail_reads_the_build_progress_and_an_older_machine_has_none() {
        let with: TaskDetail = serde_json::from_str(&r#"{"task":TASKJSON,"stageRuns":[],"approvals":[],"events":[],"buildProgress":{"scenarios":[{"id":"S1","state":"red"}],"budget":{"iterations":1,"tokens":null,"minutes":2.0,"limits":{"max_iterations":15,"max_tokens":2000000,"max_minutes":90}},"lastCheckpoint":null}}"#.replace("TASKJSON", TASK)).unwrap();
        assert_eq!(with.build_progress.unwrap().scenarios[0].id, "S1");
        let without: TaskDetail = serde_json::from_str(&format!(
            r#"{{"task":{TASK},"stageRuns":[],"approvals":[],"events":[]}}"#
        ))
        .unwrap();
        assert!(without.build_progress.is_none());
    }

    fn detail() -> TaskDetail {
        serde_json::from_str(&format!(
            r#"{{"task":{TASK},
            "stageRuns":[
              {{"stage":"triage","attempt":1,"status":"passed","costUsd":0.42,"turns":18,"startedAt":"2026-10-22T09:30:00Z","endedAt":"2026-10-22T09:33:00Z"}},
              {{"stage":"verifying","attempt":1,"status":"failed","costUsd":null,"turns":null,"startedAt":"2026-10-22T10:07:00Z","endedAt":"2026-10-22T10:11:00Z",
                "cases":[{{"title":"rejects a bad password","ok":true}},{{"title":"escapes a quoted comma","ok":false}},{{"title":"writes EF BB BF first","ok":true}}]}},
              {{"stage":"implementing","attempt":2,"status":"running","costUsd":null,"turns":null,"startedAt":"2026-10-22T10:11:00Z","endedAt":null}}],
            "approvals":[
              {{"id":"p1","kind":"awaiting_approval","requested":{{"brief":"first try","criteria":["handles a/b & c"]}},"decision":"sent_back","reason":"criteria too vague","createdAt":"2026-10-22T09:33:00Z","decidedAt":"2026-10-22T09:40:00Z"}},
              {{"id":"p2","kind":"awaiting_approval","requested":{{"brief":"Add a CSV export endpoint.","criteria":["handles a/b & c","exports UTF-8 with a BOM"],"assumptions":["CSV only"],
                 "revisions":[{{"at":"2026-10-22T09:55:00Z","before":{{"brief":"Add CSV."}},"after":{{"brief":"Add a CSV export endpoint."}}}}]}},
                 "decision":"approved","reason":null,"createdAt":"2026-10-22T09:50:00Z","decidedAt":"2026-10-22T09:58:00Z"}},
              {{"id":"t1","kind":"awaiting_test_check","requested":{{"cases":[
                 {{"title":"rejects a bad password","criterion":"handles a/b & c","approach":"run the suite"}},
                 {{"title":"escapes a quoted comma","criterion":"handles a/b & c","approach":"read the output"}},
                 {{"title":"writes EF BB BF first","criterion":"exports UTF-8 with a BOM","test":"hexdump"}}]}},
                 "decision":"approved","reason":null,"createdAt":"2026-10-22T10:00:00Z","decidedAt":"2026-10-22T10:02:00Z"}}],
            "events":[],
            "artifacts":[{{"id":"a1","stageRunId":"r9","kind":"screenshot","path":"/out/files/qa/home.png","label":"home","sha256":"x","createdAt":"2026-10-22T10:20:00Z"}}]}}"#
        ))
        .unwrap()
    }

    #[test]
    fn a_decided_approval_keeps_its_kind_reason_and_times_and_an_old_machine_s_still_loads() {
        let d = detail();
        assert_eq!(d.approvals[0].kind.as_deref(), Some("awaiting_approval"));
        assert_eq!(d.approvals[0].reason.as_deref(), Some("criteria too vague"));
        assert_eq!(
            d.approvals[0].decided_at.as_deref(),
            Some("2026-10-22T09:40:00Z")
        );
        let old: Approval =
            serde_json::from_str(r#"{"requested":{"brief":"b"},"decision":null}"#).unwrap();
        assert_eq!(old.kind, None);
        assert_eq!(
            old.kind_or_guess(),
            "awaiting_approval",
            "a plan-shaped request reads as the plan gate"
        );
        let cases: Approval =
            serde_json::from_str(r#"{"requested":{"cases":[]},"decision":null}"#).unwrap();
        assert_eq!(cases.kind_or_guess(), "awaiting_test_check");
    }

    #[test]
    fn the_latest_approval_of_a_kind_is_found_whether_or_not_it_was_decided() {
        let d = detail();
        assert!(d.open_approval().is_none(), "every gate is decided");
        let plan = d.latest_approval("awaiting_approval").expect("the plan");
        assert_eq!(plan.requested["brief"], "Add a CSV export endpoint.");
        assert_eq!(plan.decision.as_deref(), Some("approved"));
        assert!(d.latest_approval("awaiting_test_check").is_some());
        assert!(d.latest_approval("awaiting_ship").is_none());
    }

    #[test]
    fn the_plan_history_lists_send_backs_edits_and_the_approval_in_order() {
        let lines = plan_history(&detail());
        assert_eq!(
            lines,
            [
                "09:40  sent back · criteria too vague",
                "09:55  brief edited",
                "09:58  approved",
            ]
        );
    }

    fn gate(json: &str) -> Approval {
        serde_json::from_str(json).unwrap()
    }

    #[test]
    fn a_plan_gate_says_its_lane_risk_checks_and_who_approved() {
        let g = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"brief":"b","lane":"fast","laneNote":"the plan check was unsure; planned in full",
              "risk":{"level":"high","scores":{"blast_radius":2,"reversibility":1.5,"data_sensitivity":0}},
              "verdicts":{"coverage":"proceed","plan":"flag","risk":"proceed"},"flagged":["plan"],"approvers":["ana"]}}"#,
        );
        assert_eq!(g.outcome(), None);
        assert_eq!(
            g.outcome_line().as_deref(),
            Some("fast lane · the plan check was unsure; planned in full")
        );
        assert_eq!(
            g.risk_line().as_deref(),
            Some("high (blast 2 · reversibility 1.5 · data 0)")
        );
        assert_eq!(
            g.checks(),
            [
                ("coverage".to_string(), "proceed".to_string()),
                ("plan".to_string(), "flag".to_string()),
                ("risk".to_string(), "proceed".to_string())
            ]
        );
        assert_eq!(g.approvals_line().as_deref(), Some("1 of 2 (ana)"));
        let full = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"brief":"b","lane":"full","risk":{"level":"low","scores":{}}}}"#,
        );
        assert_eq!(full.outcome_line().as_deref(), Some("plan"));
        assert_eq!(full.risk_line().as_deref(), Some("low"));
        assert_eq!(
            full.approvals_line(),
            None,
            "no one has approved a low-risk plan yet, and it needs one name only"
        );
    }

    #[test]
    fn the_gate_says_how_many_names_it_needs_from_its_rule_and_the_rule_in_its_own_words() {
        let g = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"risk":{"level":"high"},"approvers":["ana"],
              "approvalRule":{"needed":3,"outside":"required","text":"Needs 3 approvers: at least one must be someone not among the code map's owners (@ana). This is an attestation: the machine takes the names as given and does not check them."}}}"#,
        );
        assert_eq!(g.approvals_line().as_deref(), Some("1 of 3 (ana)"));
        assert!(g.rule_line().unwrap().contains("attestation"));
        // A gate from before the rule: high needs two, anything else one, and there is no rule text.
        let old = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"risk":{"level":"high"},"approvers":["ana"]}}"#,
        );
        assert_eq!(
            (old.approvals_line().as_deref(), old.rule_line()),
            (Some("1 of 2 (ana)"), None)
        );
        let medium = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"risk":{"level":"medium"},"approvalRule":{"needed":1,"outside":"off","text":"Needs 1 approver."},"approvers":["ana"]}}"#,
        );
        assert_eq!(medium.approvals_line().as_deref(), Some("approved by ana"));
    }

    #[test]
    fn the_gate_says_why_the_machine_raised_the_risk_after_the_plan() {
        let g = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"risk":{"level":"high","machine":"high"},"riskRaised":"a step touches a control-plane file: CODEOWNERS"}}"#,
        );
        assert_eq!(
            g.risk_raised_line().as_deref(),
            Some("a step touches a control-plane file: CODEOWNERS")
        );
        assert_eq!(gate(r#"{"kind":"awaiting_approval","decision":null,"requested":{"risk":{"level":"low"}}}"#).risk_raised_line(), None);
    }

    #[test]
    fn a_risk_a_person_set_is_shown_with_its_reason_and_whether_it_applied() {
        let raised = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"risk":{"level":"high","machine":"medium"},"overrides":{"risk":{"level":"high","reason":"touches billing","applied":true}}}}"#,
        );
        assert_eq!(
            raised.risk_override_line().as_deref(),
            Some("you set high: applied (touches billing)")
        );
        let lowered = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"risk":{"level":"high","machine":"high"},"overrides":{"risk":{"level":"low","reason":"behind a flag","applied":false}}}}"#,
        );
        assert_eq!(
            lowered.risk_override_line().as_deref(),
            Some(
                "you set low, below the machine's high: kept as ground truth (behind a flag); approvers and Ship read high"
            )
        );
        assert_eq!(gate(r#"{"kind":"awaiting_approval","decision":null,"requested":{"risk":{"level":"low"}}}"#).risk_override_line(), None);
    }

    #[test]
    fn the_risk_line_adds_the_product_and_the_complexity_when_the_plan_stage_gave_them() {
        let g = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"risk":{"level":"medium","product":9,"complexity":"L","scores":{"blast_radius":2,"reversibility":2,"data_sensitivity":0}}}}"#,
        );
        assert_eq!(
            g.risk_line().as_deref(),
            Some("medium · product 9 · complexity L (blast 2 · reversibility 2 · data 0)")
        );
    }

    #[test]
    fn a_decided_gate_reads_its_approvers_off_the_response() {
        let g = gate(
            r#"{"kind":"awaiting_approval","decision":"approved","requested":{"risk":{"level":"high"}},"response":{"approvers":["ana","bo"],"approver":"bo"}}"#,
        );
        assert_eq!(g.approvers(), ["ana", "bo"]);
        assert_eq!(g.approvals_line().as_deref(), Some("2 of 2 (ana, bo)"));
        let one = gate(
            r#"{"kind":"awaiting_approval","decision":"approved","requested":{"risk":{"level":"low"}},"response":{"approver":"ana"}}"#,
        );
        assert_eq!(one.approvals_line().as_deref(), Some("approved by ana"));
    }

    #[test]
    fn a_triage_gate_is_a_reply_or_an_archive_with_its_text_and_reason() {
        let reply = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"outcome":"conversation","reply":"Use `pnpm dev`.","brief":"asks how"}}"#,
        );
        assert_eq!(reply.outcome(), Some("conversation"));
        assert_eq!(reply.outcome_line().as_deref(), Some("conversation"));
        assert_eq!(reply.reply().as_deref(), Some("Use `pnpm dev`."));
        let archive = gate(
            r#"{"kind":"awaiting_approval","decision":null,"requested":{"outcome":"archive","archiveReason":"duplicate"}}"#,
        );
        assert_eq!(
            archive.outcome_line().as_deref(),
            Some("archive (duplicate)")
        );
        assert_eq!(archive.archive_reason().as_deref(), Some("duplicate"));
        let legacy =
            gate(r#"{"kind":"awaiting_approval","decision":null,"requested":{"brief":"b"}}"#);
        assert_eq!(
            (
                legacy.outcome_line(),
                legacy.risk_line(),
                legacy.approvals_line()
            ),
            (None, None, None)
        );
        assert!(legacy.checks().is_empty());
    }

    #[test]
    fn the_scenarios_come_from_the_plan_gate_that_carries_them_and_a_legacy_test_check_still_wins()
    {
        let plan_only: TaskDetail = serde_json::from_str(&format!(
            r#"{{"task":{TASK},"stageRuns":[],"events":[],"approvals":[{{"id":"p","kind":"awaiting_approval","decision":null,
              "requested":{{"brief":"b","cases":[{{"title":"t","criterion":"c1","approach":"run it"}}]}}}}]}}"#
        ))
        .unwrap();
        assert_eq!(plan_only.cases().len(), 1);
        assert_eq!(
            plan_only.cases_approval().map(|a| a.kind_or_guess()),
            Some("awaiting_approval")
        );
        let legacy = detail();
        assert_eq!(
            legacy.cases_approval().map(|a| a.kind_or_guess()),
            Some("awaiting_test_check")
        );
        assert_eq!(legacy.cases().len(), 3);
        let none: TaskDetail = serde_json::from_str(&format!(r#"{{"task":{TASK},"stageRuns":[],"events":[],"approvals":[{{"id":"p","kind":"awaiting_approval","decision":null,"requested":{{"brief":"b"}}}}]}}"#)).unwrap();
        assert!(none.cases_approval().is_none() && none.cases().is_empty());
    }

    #[test]
    fn a_run_knows_how_long_it_took_and_a_running_one_counts_from_its_start() {
        let d = detail();
        assert_eq!(
            d.stage_runs[0]
                .took(unix_secs("2026-10-22T12:00:00Z").unwrap())
                .as_deref(),
            Some("3m")
        );
        assert_eq!(
            d.stage_runs[2]
                .took(unix_secs("2026-10-22T10:15:00Z").unwrap())
                .as_deref(),
            Some("4m")
        );
        let bare: StageRun =
            serde_json::from_str(r#"{"stage":"triage","attempt":1,"status":"passed"}"#).unwrap();
        assert_eq!(bare.took(0), None);
        assert!(bare.cases.is_empty());
    }

    #[test]
    fn artifacts_load_and_an_old_machine_without_them_still_does() {
        let d = detail();
        assert_eq!(d.artifacts.len(), 1);
        assert_eq!(d.artifacts[0].kind, "screenshot");
        let old: TaskDetail = serde_json::from_str(&format!(
            r#"{{"task":{TASK},"stageRuns":[],"approvals":[],"events":[]}}"#
        ))
        .unwrap();
        assert!(old.artifacts.is_empty());
    }

    #[test]
    fn cases_name_the_criterion_they_prove_and_carry_verifying_s_verdict() {
        let d = detail();
        let cases = d.cases();
        assert_eq!(cases.len(), 3);
        assert_eq!(cases[0].criterion.as_deref(), Some("handles a/b & c"));
        assert_eq!(cases[1].criterion.as_deref(), Some("handles a/b & c"));
        assert_eq!(
            cases[2].criterion.as_deref(),
            Some("exports UTF-8 with a BOM")
        );
        assert_eq!(cases[0].title, "rejects a bad password");
        assert_eq!(cases[0].approach, "run the suite");
        assert_eq!(cases[0].result, Some(true));
        assert_eq!(cases[1].result, Some(false));
        assert_eq!(
            cases[2].approach, "hexdump",
            "an older `test` field still reads as the approach"
        );
    }

    #[test]
    fn the_criteria_summary_has_a_row_per_criterion_with_plan_cases_and_verify_columns() {
        let d = detail();
        let rows = criteria_summary(&d);
        let names: Vec<&str> = rows.iter().map(|r| r.criterion.as_str()).collect();
        assert_eq!(
            names,
            [
                "handles a/b & c",
                "exports UTF-8 with a BOM",
                "declares charset in header"
            ]
        );
        assert_eq!(
            (rows[0].planned, rows[0].cases, rows[0].verify),
            (Some(true), 2, Some((1, 2)))
        );
        assert_eq!(
            (rows[1].planned, rows[1].cases, rows[1].verify),
            (Some(true), 1, Some((1, 1)))
        );
        assert_eq!(
            (rows[2].planned, rows[2].cases, rows[2].verify),
            (Some(false), 0, None)
        );
        let bare: TaskDetail = serde_json::from_str(&format!(
            r#"{{"task":{TASK},"stageRuns":[],"approvals":[],"events":[]}}"#
        ))
        .unwrap();
        let rows = criteria_summary(&bare);
        assert_eq!(rows.len(), 2);
        assert_eq!(
            rows[0].planned, None,
            "no plan yet: the column is empty, not a cross"
        );
    }
}

#[cfg(test)]
pub(crate) mod engine_tests {
    use super::*;

    pub const PACKS: &str = r#"[
        {"id":"triage","agent":"triage","kind":"agent","engines":{"default":"claude:opus","allowed":["claude:opus","codex:sol"]},"states":["triage"]},
        {"id":"test_design","agent":"test-designer","kind":"agent","engines":{"default":"claude:sonnet","allowed":["claude:sonnet"]},"states":["test_design"]},
        {"id":"evidence","agent":null,"kind":"script","engines":{"default":"claude:haiku","allowed":["claude:haiku"]},"states":["evidence"]},
        {"id":"slack_triage","agent":"slack-triage","kind":"agent","engines":{"default":"claude:haiku","allowed":["claude:haiku","codex:luna"]},"states":[]}]"#;
    pub const ENGINES: &str = r#"[
        {"id":"claude:opus","runtime":"claude","modelId":"claude-opus-5-5","auth":"subscription","status":"ga","available":true},
        {"id":"claude:sonnet","runtime":"claude","modelId":"claude-sonnet-5-5","auth":"subscription","status":"ga","available":true,"spentThisMonthUsd":20,"budgetUsd":20},
        {"id":"codex:sol","runtime":"codex","modelId":"gpt-5.6-terra","auth":"chatgpt","status":"preview","available":false,"reason":"no ~/.codex/auth.json"}]"#;

    /// A `GET /metrics` answer; `by_engine` adds two `byEngine` rows, claude:opus and the runs with none.
    pub fn metrics_json(by_engine: bool) -> String {
        let rows = r#""byEngine":[{"engine":"claude:opus","stageRuns":12,"firstPassRate":0.75,"escalations":1,"rateLimited":2,"meanTurns":14.5,"meanDurationMs":90000,"costUsd":4.2},
            {"engine":null,"stageRuns":3,"firstPassRate":null,"escalations":0,"rateLimited":0,"meanTurns":null,"meanDurationMs":null,"costUsd":0}],"futureKey""#;
        if by_engine {
            tests::METRICS_JSON.replace(r#""futureKey""#, rows)
        } else {
            tests::METRICS_JSON.to_string()
        }
    }

    pub fn catalog() -> EngineCatalog {
        EngineCatalog {
            packs: serde_json::from_str(PACKS).unwrap(),
            engines: serde_json::from_str(ENGINES).unwrap(),
        }
    }

    #[test]
    fn a_task_and_a_run_from_before_engines_still_parse() {
        let task: Task = serde_json::from_str(&tests::task_json("")).unwrap();
        assert!(task.stages.is_empty());
        let task: Task =
            serde_json::from_str(&tests::task_json(r#","stages":{"triage":"codex:sol"}"#)).unwrap();
        assert_eq!(
            task.stages.get("triage").map(String::as_str),
            Some("codex:sol")
        );
        let old: StageRun =
            serde_json::from_str(r#"{"stage":"triage","attempt":1,"status":"running"}"#).unwrap();
        assert_eq!(old.engine, None);
    }

    #[test]
    fn only_the_packs_a_task_runs_are_offered_and_an_engine_without_its_credential_is_off_with_why()
    {
        let catalog = catalog();
        let ids: Vec<&str> = catalog.task_packs().iter().map(|p| p.id.as_str()).collect();
        assert_eq!(ids, ["triage", "test_design"]);
        let choices = catalog.choices(catalog.task_packs()[0]);
        assert_eq!(choices.len(), 3);
        assert_eq!(
            (choices[0].engine.as_deref(), choices[0].label.as_str()),
            (None, "default (claude:opus)")
        );
        assert_eq!(choices[1].off, None);
        assert_eq!(choices[2].engine.as_deref(), Some("codex:sol"));
        assert_eq!(choices[2].off.as_deref(), Some("no ~/.codex/auth.json"));
    }

    #[test]
    fn a_detail_from_before_the_ship_view_parses_and_a_new_one_carries_it() {
        let task = tests::task_json("");
        let old: TaskDetail = serde_json::from_str(&format!(
            r#"{{"task":{task},"stageRuns":[],"approvals":[],"events":[]}}"#
        ))
        .unwrap();
        assert_eq!(old.ship, None);
        let null: TaskDetail = serde_json::from_str(&format!(
            r#"{{"task":{task},"stageRuns":[],"approvals":[],"events":[],"ship":null}}"#
        ))
        .unwrap();
        assert_eq!(null.ship, None);
        let new: TaskDetail = serde_json::from_str(&format!(
            r#"{{"task":{task},"stageRuns":[],"approvals":[],"events":[],"ship":{{"pr":{{"slug":"o/a","number":3,"url":"https://github.com/o/a/pull/3"}},"head":"abc","ready":false,
            "checklist":[{{"id":"ci","ok":false,"detail":"CI is running"}}],"autoMerge":{{"allowed":false,"reason":"not ready"}},"review":{{"required":null,"by":null}},
            "fixRounds":2,"queued":false,"quietSince":"2026-11-04T10:00:00.000Z","lastEvent":{{"class":"noise","at":"t"}},"at":"t"}}}}"#
        ))
        .unwrap();
        let ship = new.ship.unwrap();
        assert_eq!(
            (ship.pr.number, ship.fix_rounds, ship.review.required),
            (3, 2, None)
        );
        assert_eq!(
            ship.checklist,
            vec![ShipItem {
                id: "ci".into(),
                ok: false,
                detail: "CI is running".into()
            }]
        );
        let sparse: ShipView = serde_json::from_str("{}").unwrap();
        assert!(!sparse.ready && sparse.checklist.is_empty());
    }

    #[test]
    fn awaiting_ship_and_reviewing_memory_are_watching_and_retro_until_the_machine_waits_on_you() {
        let mut task: Task = serde_json::from_str(&tests::task_json("")).unwrap();
        task.state = "awaiting_ship".into();
        assert_eq!(task.status_label(), "watching the PR");
        task.waiting_on_you = true;
        assert_eq!(task.status_label(), "choose ship");
        task.state = "reviewing_memory".into();
        assert_eq!(task.status_label(), "review memory");
        task.waiting_on_you = false;
        assert_eq!(task.status_label(), "retro");
        assert_eq!(task.look(), Look::Working);
    }
}
