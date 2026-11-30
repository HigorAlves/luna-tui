//! Talks to the machine: blocking HTTP calls for commands, and a background thread that
//! follows the `/events` stream and hands each message to the UI over a channel.

use std::{
    env,
    io::{BufRead, BufReader},
    sync::{
        Arc, RwLock,
        atomic::{AtomicBool, Ordering},
        mpsc::Sender,
    },
    thread,
    time::Duration,
};

use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use ureq::{
    Agent, Body,
    config::ConfigBuilder,
    http::{HeaderValue, Response},
    typestate::AgentScope,
};

use crate::backlog::BacklogEntry;
use crate::compliance::{self, ActError, ComplianceDraft, DraftsResponse};
use crate::economy::Economy;
use crate::model::{
    EngineCatalog, EngineInfo, Health, JiraIssueHit, JiraStatus, Metrics, PlanEdit, PrAction,
    PrSnapshot, SlackMetrics, SlackOption, SlackSnapshot, SlackWatch, Slots, StreamMessage, Task,
    TaskDetail, TaskDiff, TestCase, TicketText,
};
use crate::tickets::{TicketEntry, encode_key};

const RECONNECT_EVERY: Duration = Duration::from_secs(2);
const REQUEST_TIMEOUT: Duration = Duration::from_secs(10);
/// A poll asks GitHub or Slack about every item, so it may take far longer than a click.
const POLL_TIMEOUT: Duration = Duration::from_secs(120);
/// A planning-chat turn is one model run that reads the repo: up to nine minutes.
const CHAT_TIMEOUT: Duration = Duration::from_secs(9 * 60);
/// A design spec waits on up to ten minutes of model run, an audit on up to twenty and the app's start: nothing is kept on the machine, so the call waits.
const DESIGN_TIMEOUT: Duration = Duration::from_secs(30 * 60);
const PROBE_TIMEOUT: Duration = Duration::from_millis(500);

/// Where `pnpm dev` runs the machine, on the host.
pub const DEV_URL: &str = "http://127.0.0.1:4317";
/// Where `pnpm start` publishes the machine's container.
pub const DOCKER_URL: &str = "http://127.0.0.1:4318";

/// What the stream thread reports.
pub enum Incoming {
    Online,
    Offline(String),
    Message(StreamMessage),
    /// A `/tasks/:id` answer, fetched off the UI thread.
    Detail {
        id: String,
        detail: Option<TaskDetail>,
    },
    /// A `/tasks/:id/diff` answer: the files, and `file`'s patch when one was asked for.
    /// `generation` is the app's diff generation when the fetch left; an answer from an
    /// older one is stale (the branch moved meanwhile) and is dropped.
    Diff {
        id: String,
        file: Option<String>,
        diff: Result<TaskDiff, String>,
        generation: u64,
    },
    /// The watch picker's completions (user groups, channels), fetched off the UI thread when the Slack view opens.
    SlackCatalog {
        groups: Vec<SlackOption>,
        channels: Vec<SlackOption>,
    },
    /// A `/jira/search` answer for `query`, fetched off the UI thread; dropped when the prompt has moved on.
    JiraHits {
        query: String,
        hits: Result<Vec<JiraIssueHit>, String>,
    },
    /// The answer to `R` in Pulls, polled off the UI thread.
    PrsPolled(Result<PrSnapshot, String>),
    /// The same for the All repos tab; an older machine answers with an error, which the tab shows.
    PrsAllPolled(Result<PrSnapshot, ListError>),
    /// The answer to `R` in Slack, polled off the UI thread.
    SlackPolled(Result<SlackSnapshot, String>),
    /// A design route's answer (the repo it was asked on beside it), fetched off the UI thread.
    Design(Result<(crate::design::DesignReport, Option<String>), String>),
    /// The foreman's answer to a question, fetched off the UI thread.
    Foreman(Result<crate::foreman::Reply, String>),
    /// The planner's answer to one chat turn; `generation` is the talk's when the turn left.
    TicketChat {
        generation: u64,
        result: Result<crate::ticket_chat::Reply, String>,
    },
}

#[derive(Clone)]
pub struct Machine {
    /// The machine in use. The stream thread re-picks it on every reconnect.
    base: Arc<RwLock<String>>,
    candidates: Vec<String>,
    agent: Agent,
    /// For the calls that wait on a poll of GitHub or Slack.
    slow: Agent,
    /// For the planning chat, whose turns wait on a model run.
    chat: Agent,
    /// For the design routes (`DESIGN_TIMEOUT`).
    design: Agent,
    /// The machine's API token, sent on every call; see `api_token`.
    token: Option<String>,
    /// Set when a decision was refused `stale_gate`; `take_stale` reads and clears it.
    stale: Arc<AtomicBool>,
}

type Reply = Result<Response<Body>, ureq::Error>;

/// Why a call for the All repos list failed, keeping the HTTP status beside the message: only a 404 says the machine lacks the route.
#[derive(Debug, Clone, PartialEq)]
pub struct ListError {
    /// The machine's status, or none when it never answered.
    pub status: Option<u16>,
    pub message: String,
}

impl ListError {
    #[cfg(test)]
    pub fn new(status: Option<u16>, message: impl Into<String>) -> Self {
        Self {
            status,
            message: message.into(),
        }
    }

    /// The machine answered 404: an older machine without `/github/prs/all`.
    pub fn not_found(&self) -> bool {
        self.status == Some(404)
    }
}

impl std::fmt::Display for ListError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

impl Machine {
    /// `HARDNESS_MACHINE_URL`, or whichever of the dev and Docker machines is up (dev first).
    pub fn from_env() -> Self {
        let candidates = candidates(env::var("HARDNESS_MACHINE_URL").ok());
        let token = api_token();
        let base = pick_up(&candidates, &token);
        Self::with(base, candidates, token)
    }

    fn with(base: String, candidates: Vec<String>, token: Option<String>) -> Self {
        let agent = builder(&token)
            .http_status_as_error(false)
            .timeout_global(Some(REQUEST_TIMEOUT))
            .build()
            .into();
        let slow = builder(&token)
            .http_status_as_error(false)
            .timeout_global(Some(POLL_TIMEOUT))
            .build()
            .into();
        let chat = builder(&token)
            .http_status_as_error(false)
            .timeout_global(Some(CHAT_TIMEOUT))
            .build()
            .into();
        let design = builder(&token)
            .http_status_as_error(false)
            .timeout_global(Some(DESIGN_TIMEOUT))
            .build()
            .into();
        Self {
            base: Arc::new(RwLock::new(base)),
            candidates,
            agent,
            slow,
            chat,
            design,
            token,
            stale: Arc::new(AtomicBool::new(false)),
        }
    }

    /// A machine at a known address, for tests that stand up their own.
    #[cfg(test)]
    pub fn at(base: &str) -> Self {
        Self::at_with_token(base, None)
    }

    #[cfg(test)]
    pub fn at_with_token(base: &str, token: Option<String>) -> Self {
        Self::with(base.to_string(), vec![base.to_string()], token)
    }

    pub fn base(&self) -> String {
        self.base.read().map(|b| b.clone()).unwrap_or_default()
    }

    /// Follows `/events` on a background thread; see `spawn_stream`.
    pub fn follow_stream(&self, tx: Sender<Incoming>) {
        spawn_stream(
            Arc::clone(&self.base),
            self.candidates.clone(),
            self.token.clone(),
            tx,
        );
    }

    fn url(&self, path: &str) -> String {
        format!("{}{path}", self.base())
    }

    /// Turns a reply into its JSON body, or the machine's error message.
    fn json(reply: Reply) -> Result<Value, String> {
        Self::coded(reply).map_err(|(_, message)| message)
    }

    /// `json`, keeping the machine's error code (`stage_started`) beside its message.
    fn coded(reply: Reply) -> Result<Value, (String, String)> {
        Self::coded_body(reply).map_err(|(code, message, _)| (code, message))
    }

    /// `coded`, and the whole error body with it, for the refusals that carry more than a message (`gaps`).
    fn coded_body(reply: Reply) -> Result<Value, (String, String, Value)> {
        let mut response = reply.map_err(|e| {
            (
                String::new(),
                format!("machine unreachable: {e}"),
                Value::Null,
            )
        })?;
        let status = response.status().as_u16();
        if status == 204 {
            return Ok(Value::Null);
        }
        let body: Value = response.body_mut().read_json().map_err(|e| {
            (
                String::new(),
                format!("unexpected reply from the machine: {e}"),
                Value::Null,
            )
        })?;
        if status >= 400 {
            let code = body["error"].as_str().unwrap_or_default().to_string();
            // A 409 `not_schedulable` names what the item waits for: the message carries it.
            if body["blockedBy"].is_array() {
                return Err((code, crate::backlog::refusal_text(&body), body));
            }
            let message = body["message"]
                .as_str()
                .unwrap_or("request failed")
                .to_string();
            return Err((code, message, body));
        }
        Ok(body)
    }

    fn typed<T: DeserializeOwned>(reply: Reply) -> Result<T, String> {
        serde_json::from_value(Self::json(reply)?).map_err(|e| format!("unexpected reply: {e}"))
    }

    fn post(&self, path: &str, body: Value) -> Result<Task, String> {
        Self::typed(self.agent.post(self.url(path)).send_json(body))
    }

    pub fn tasks(&self) -> Result<Vec<Task>, String> {
        Self::typed(self.agent.get(self.url("/tasks")).call())
    }

    /// The stage pool, from `/health`.
    pub fn health(&self) -> Result<Health, String> {
        match self.agent.get(self.url("/health")).call() {
            // A machine that cannot do its job (no GitHub token, no git identity, stub stages) answers 503 with its problems and still its pool.
            Ok(mut response) if response.status().as_u16() == 503 => response
                .body_mut()
                .read_json()
                .map_err(|e| format!("unexpected reply from the machine: {e}")),
            reply => Self::typed(reply),
        }
    }

    /// Take no new work; running stages finish.
    pub fn drain(&self) -> Result<Slots, String> {
        Self::typed(self.agent.post(self.url("/drain")).send_json(json!({})))
    }

    /// Carry on claiming from the queue.
    pub fn resume_claims(&self) -> Result<Slots, String> {
        Self::typed(self.agent.post(self.url("/resume")).send_json(json!({})))
    }

    /// Resize the pool at run time.
    pub fn set_slots(&self, max: u64) -> Result<Slots, String> {
        Self::typed(
            self.agent
                .patch(self.url("/slots"))
                .send_json(json!({ "max": max })),
        )
    }

    /// Metrics for a window: `7d` or `30d`.
    /// One repo's numbers (`Some(None)` is the tasks with no repo); `group` adds a row per
    /// `repo` or per `engine`.
    pub fn metrics_for(
        &self,
        since: &str,
        repo: Option<Option<&str>>,
        group: Option<&str>,
    ) -> Result<Metrics, String> {
        let mut query = format!("/metrics?since={since}");
        if let Some(repo) = repo {
            query.push_str(&format!("&repo={}", urlencoding(repo.unwrap_or(""))));
        }
        if let Some(group) = group {
            query.push_str(&format!("&groupBy={group}"));
        }
        Self::typed(self.agent.get(self.url(&query)).call())
    }

    pub fn detail(&self, id: &str) -> Result<TaskDetail, String> {
        Self::typed(self.agent.get(self.url(&format!("/tasks/{id}"))).call())
    }

    /// The task branch against its base; with `file`, that file's patch too.
    pub fn diff(&self, id: &str, file: Option<&str>) -> Result<TaskDiff, String> {
        let query = file
            .map(|f| format!("?file={}", urlencoding(f)))
            .unwrap_or_default();
        Self::typed(
            self.agent
                .get(self.url(&format!("/tasks/{id}/diff{query}")))
                .call(),
        )
    }

    pub fn create(&self, text: &TicketText) -> Result<Task, String> {
        self.post(
            "/tasks",
            json!({
                "title": text.title,
                "description": text.description,
                "criteria": text.criteria,
                "repoPath": text.repo_path,
            }),
        )
    }

    pub fn update(&self, id: &str, text: &TicketText) -> Result<Task, String> {
        let body = json!({
            "title": text.title,
            "description": text.description,
            "criteria": text.criteria,
            "repoPath": text.repo_path,
        });
        Self::typed(
            self.agent
                .patch(self.url(&format!("/tasks/{id}")))
                .send_json(body),
        )
    }

    /// Edits triage's proposed plan while it awaits your approval. Slices aren't sent: they
    /// stay as triage wrote them.
    pub fn edit_plan(&self, id: &str, edit: &PlanEdit) -> Result<Task, String> {
        let body = json!({ "brief": edit.brief, "criteria": edit.criteria, "assumptions": edit.assumptions });
        Self::typed(
            self.agent
                .patch(self.url(&format!("/tasks/{id}/plan")))
                .send_json(body),
        )
    }

    /// Corrects the Triage Record at a gate: `(key, value)` pairs from `RECORD_FIELDS`, enum values only.
    pub fn edit_record(&self, id: &str, changes: &[(String, String)]) -> Result<Task, String> {
        let body: serde_json::Map<String, Value> = changes
            .iter()
            .map(|(k, v)| (k.clone(), Value::String(v.clone())))
            .collect();
        Self::typed(
            self.agent
                .patch(self.url(&format!("/tasks/{id}/record")))
                .send_json(Value::Object(body)),
        )
    }

    /// Replaces test_design's cases while they wait for your check.
    pub fn edit_cases(&self, id: &str, cases: &[TestCase]) -> Result<Task, String> {
        let cases: Vec<Value> = cases
            .iter()
            .map(|c| json!({ "title": c.title, "criterion": c.criterion, "approach": c.approach }))
            .collect();
        Self::typed(
            self.agent
                .patch(self.url(&format!("/tasks/{id}/cases")))
                .send_json(json!({ "cases": cases })),
        )
    }

    /// `GET /packs` and `GET /engines` together: what each stage may run on, and what this
    /// machine has the credentials for. A machine from before engines answers neither.
    pub fn engine_catalog(&self) -> Result<EngineCatalog, String> {
        let packs = Self::typed(self.agent.get(self.url("/packs")).call())?;
        let engines = Self::typed(self.agent.get(self.url("/engines")).call())?;
        Ok(EngineCatalog { packs, engines })
    }

    /// `GET /engines`: each engine's credential, and this month's spend against its cap.
    /// Each repository's image and graph health; a machine from before them answers 404.
    pub fn repo_health(&self) -> Result<Vec<crate::model::RepoHealth>, String> {
        Self::typed(self.agent.get(self.url("/repos")).call())
    }

    /// Approves the exact base the repository's luna.yaml names now; the machine refuses any other reference.
    pub fn approve_base(&self, repo: &str, base: &str) -> Result<(), String> {
        Self::json(
            self.agent
                .post(self.url("/repos/base/approve"))
                .send_json(json!({ "repo": repo, "base": base })),
        )
        .map(|_| ())
    }

    pub fn engines(&self) -> Result<Vec<EngineInfo>, String> {
        Self::typed(self.agent.get(self.url("/engines")).call())
    }

    /// Sets the task's engine for one pack; `None` goes back to luna.yaml's, else the pack's default.
    pub fn set_stage_engine(
        &self,
        id: &str,
        pack: &str,
        engine: Option<&str>,
    ) -> Result<Task, String> {
        let reply = self
            .agent
            .patch(self.url(&format!("/tasks/{id}/stages")))
            .send_json(json!({ "stages": { pack: engine } }));
        let body = Self::coded(reply).map_err(|(code, message)| match code.as_str() {
            "stage_started" => format!("{pack} already ran on this ticket; its engine stays"),
            _ => message,
        })?;
        serde_json::from_value(body).map_err(|e| format!("unexpected reply: {e}"))
    }

    pub fn delete(&self, id: &str) -> Result<(), String> {
        Self::json(self.agent.delete(self.url(&format!("/tasks/{id}"))).call()).map(|_| ())
    }

    pub fn start(&self, id: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/start"), json!({}))
    }

    /// A setup-only task for the checkout at `repo_path`: the setup pack proposes its luna.yaml,
    /// approving writes the file and closes the task.
    pub fn setup_repo(&self, repo_path: &str) -> Result<Task, String> {
        self.post("/repos/setup", json!({ "repoPath": repo_path }))
    }

    /// Approves (or sends back) whatever the task waits on, with an optional reason, as
    /// `LUNA_APPROVER` when it is set: a plan of High risk needs two distinct names.
    /// `approval` is the id of the gate the person was looking at: a machine that finds it is not the open one refuses (see `take_stale`).
    pub fn decide(
        &self,
        id: &str,
        approve: bool,
        reason: Option<&str>,
        approval: Option<&str>,
    ) -> Result<Task, String> {
        self.decision(
            id,
            decision_body(approve, reason, approver().as_deref(), approval),
        )
    }

    /// Posts a decision. A `409 stale_gate` (the gate it names was answered meanwhile: the machine answers an escalated stop by itself
    /// after a wait) comes back as the machine's own words and sets the flag `take_stale` reads, so the board can refresh the card.
    fn decision(&self, id: &str, body: Value) -> Result<Task, String> {
        let reply = self
            .agent
            .post(self.url(&format!("/tasks/{id}/decision")))
            .send_json(body);
        let body =
            Self::coded(reply).map_err(|(code, message)| self.noting_stale(&code, message))?;
        serde_json::from_value(body).map_err(|e| format!("unexpected reply: {e}"))
    }

    fn noting_stale(&self, code: &str, message: String) -> String {
        if code == "stale_gate" {
            self.stale.store(true, Ordering::SeqCst);
        }
        message
    }

    /// Whether a decision was refused because its gate had been answered since (once: reading it clears it).
    pub fn take_stale(&self) -> bool {
        self.stale.swap(false, Ordering::SeqCst)
    }

    /// Approves as `decide` does, excusing `untestable` criteria at a plan gate whose coverage report has gaps. A plan with a gap
    /// left answers `409 coverage_gaps`: that comes back as `Refused::CoverageGaps`, so the board can offer the picker.
    pub fn approve_excusing(
        &self,
        id: &str,
        untestable: &[String],
        approval: Option<&str>,
    ) -> Result<Task, Refused> {
        let reply = self
            .agent
            .post(self.url(&format!("/tasks/{id}/decision")))
            .send_json(approval_body(untestable, approver().as_deref(), approval));
        let body = Self::coded_body(reply).map_err(|(code, message, body)| {
            let message = self.noting_stale(&code, message);
            refusal_of(code, message, &body)
        })?;
        serde_json::from_value(body).map_err(|e| Refused::Other(format!("unexpected reply: {e}")))
    }

    /// Holds (or releases) the machine's automatic answer to the stop `id` waits at: held, only a person answers it. A machine
    /// older than the route answers 404, which comes back as a short plain error rather than its page.
    pub fn hold_gate(&self, id: &str, hold: bool) -> Result<(), String> {
        let reply = self
            .agent
            .post(self.url(&format!("/tasks/{id}/gate/hold")))
            .send_json(json!({ "hold": hold }));
        if reply
            .as_ref()
            .is_ok_and(|response| response.status().as_u16() == 404)
        {
            return Err("this machine does not know how to hold a stop yet".to_string());
        }
        Self::json(reply).map(|_| ())
    }

    /// Keeps a split card as one card: the split gate approved with `keepWhole`, recorded with the approver's name. Only a split gate takes it.
    pub fn keep_whole(&self, id: &str, approval: Option<&str>) -> Result<Task, String> {
        let mut body = json!({ "decision": "approved", "keepWhole": true });
        if let Some(name) = approver() {
            body["approver"] = json!(name);
        }
        name_the_gate(&mut body, approval);
        self.decision(id, body)
    }

    /// Rejects the plan the task waits on: the card ends archived as rejected and the comment is kept. Only the plan gate takes it.
    pub fn reject(&self, id: &str, comment: &str, approval: Option<&str>) -> Result<Task, String> {
        self.decision(id, reject_body(comment, approver().as_deref(), approval))
    }

    /// Approves the memory review without writing its proposed rules to project-context.md.
    pub fn approve_skipping_rules(&self, id: &str, approval: Option<&str>) -> Result<Task, String> {
        let mut body =
            json!({ "decision": "approved", "applyRules": false, "reason": "rules skipped" });
        name_the_gate(&mut body, approval);
        self.decision(id, body)
    }

    pub fn answer(&self, id: &str, answers: &[(String, String)]) -> Result<Task, String> {
        let answers: serde_json::Map<String, Value> = answers
            .iter()
            .map(|(q, a)| (q.clone(), Value::String(a.clone())))
            .collect();
        self.post(
            &format!("/tasks/{id}/answers"),
            json!({ "answers": answers }),
        )
    }

    pub fn abort(&self, id: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/abort"), json!({}))
    }

    /// Posts triage's open questions where the ticket came from (the machine does it once; asking again posts nothing new).
    pub fn post_questions(&self, id: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/questions/post"), json!({}))
    }

    /// Ends the ticket as archived, with one of `ARCHIVE_REASONS`.
    pub fn archive(&self, id: &str, reason: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/archive"), json!({ "reason": reason }))
    }

    /// Asks the foreman about the open cards; `history` is the last turns of the talk. It waits for a model run, so it uses the long timeout.
    pub fn foreman(
        &self,
        question: &str,
        history: &[crate::foreman::Turn],
    ) -> Result<crate::foreman::Reply, String> {
        let history: Vec<Value> = history
            .iter()
            .map(|t| json!({ "who": t.who, "text": t.text }))
            .collect();
        Self::typed(
            self.slow
                .post(self.url("/foreman"))
                .send_json(json!({ "question": question, "history": history })),
        )
    }

    /// One turn of the planning chat. It waits for a model run over the repo, so it uses the nine-minute agent.
    pub fn ticket_chat(
        &self,
        request: &crate::ticket_chat::Request,
    ) -> Result<crate::ticket_chat::Reply, String> {
        Self::typed(self.chat.post(self.url("/ticket-chat")).send_json(request))
    }

    /// A design spec from a Figma link, on a repo the machine knows. It waits on a model run, so it uses the thirty-minute agent.
    pub fn design_spec(
        &self,
        repo: &str,
        link: &str,
    ) -> Result<crate::design::DesignReport, String> {
        let mut report: crate::design::DesignReport = Self::typed(
            self.design
                .post(self.url("/design/spec"))
                .send_json(json!({ "repo": repo, "link": link })),
        )?;
        report.with_link(link);
        Ok(report)
    }

    /// An accessibility audit of one of the repo's QA targets, by name.
    pub fn design_audit(
        &self,
        repo: &str,
        target: &str,
    ) -> Result<crate::design::DesignReport, String> {
        Self::typed(
            self.design
                .post(self.url("/design/audit"))
                .send_json(json!({ "repo": repo, "target": target })),
        )
    }

    /// Approves an escalation with the design turned off for the card (`design: "off"`), after the question about the spent design budget.
    pub fn decide_design_off(
        &self,
        id: &str,
        reason: Option<&str>,
        approval: Option<&str>,
    ) -> Result<Task, String> {
        let mut body = decision_body(true, reason, approver().as_deref(), approval);
        body["design"] = json!("off");
        self.decision(id, body)
    }

    /// Says whether the card's Evidence Pack was useful (`y` / `n`), with a short note for a no. The machine keeps it as ground truth; it labels no decision.
    pub fn evidence_feedback(
        &self,
        id: &str,
        useful: bool,
        note: Option<&str>,
    ) -> Result<Task, String> {
        self.post(
            &format!("/tasks/{id}/evidence/feedback"),
            evidence_feedback_body(useful, note),
        )
    }

    /// Dismisses a finding the last Verify reported (the card waits at the ship gate, or its PR is watched); the reason is kept as ground truth, out of the stream.
    pub fn dismiss_finding(
        &self,
        id: &str,
        finding: &str,
        reason: Option<&str>,
    ) -> Result<Task, String> {
        self.post(
            &format!("/tasks/{id}/findings/{}/dismiss", path_segment(finding)),
            dismiss_body(reason),
        )
    }

    /// Waives a design finding at the sign-off: `kind` is `not_a_difference` or `accepted`, and the reason (3 to 500 characters) is kept as ground truth.
    pub fn waive_design_finding(
        &self,
        id: &str,
        finding: &str,
        kind: &str,
        reason: &str,
    ) -> Result<Task, String> {
        self.post(
            &format!(
                "/tasks/{id}/design/findings/{}/waive",
                path_segment(finding)
            ),
            json!({ "kind": kind, "reason": reason }),
        )
    }

    /// Adds a finding Verify missed, with a severity (`blocker`, `should_fix`, `nit`) and a title.
    pub fn add_finding(&self, id: &str, severity: &str, title: &str) -> Result<Task, String> {
        self.post(
            &format!("/tasks/{id}/findings"),
            json!({ "severity": severity, "title": title }),
        )
    }

    /// Corrects the reason an escalation was decided with, to one of `ESCALATION_REASONS`; the card stays where it is.
    pub fn correct_escalation_reason(&self, id: &str, reason: &str) -> Result<Task, String> {
        self.post(
            &format!("/tasks/{id}/escalation-reason"),
            json!({ "reason": reason }),
        )
    }

    pub fn resume(&self, id: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/resume"), json!({}))
    }

    /// A card watching its PR runs its route's first stage again now (a re-review, a CI watch, addressing the threads), on the PR's head as it is now.
    pub fn rewatch(&self, id: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/rewatch"), json!({}))
    }

    /// Removes the task's worktree from disk; the task and its branch stay.
    pub fn remove_worktree(&self, id: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/worktree/remove"), json!({}))
    }

    /// The ranked backlog.
    pub fn backlog(&self) -> Result<Vec<BacklogEntry>, String> {
        Self::typed(self.agent.get(self.url("/backlog")).call())
    }

    /// A repository's economy; a 404 is the machine running with the economy off.
    pub fn economy(&self, repo: &str) -> Result<Economy, String> {
        let reply = self
            .agent
            .get(self.url("/economy"))
            .query("repo", repo)
            .call();
        if reply.as_ref().is_ok_and(|r| r.status().as_u16() == 404) {
            return Err(crate::economy::OFF.to_string());
        }
        Self::typed(reply)
    }

    /// `POST /economy/<path>` with the repository and `extra` fields; the machine's answer body.
    pub fn economy_act(&self, path: &str, repo: &str, extra: Value) -> Result<Value, String> {
        let mut body = json!({ "repo": repo });
        if let (Some(out), Some(add)) = (body.as_object_mut(), extra.as_object()) {
            out.extend(add.clone());
        }
        Self::json(
            self.agent
                .post(self.url(&format!("/economy/{path}")))
                .send_json(body),
        )
    }

    /// The tickets the ticket machine holds, with their drafts.
    pub fn tickets(&self) -> Result<Vec<TicketEntry>, String> {
        Self::typed(self.agent.get(self.url("/tickets")).call())
    }

    /// A tap on a ticket: `approve`, `edit`, `ignore`, `card` or `backlog`; `body` carries the draft id and hash (and the text for an edit).
    pub fn ticket_act(&self, key: &str, action: &str, body: Value) -> Result<(), String> {
        Self::json(
            self.agent
                .post(self.url(&format!("/tickets/{}/{action}", encode_key(key))))
                .send_json(body),
        )
        .map(|_| ())
    }

    /// The manager's drafts, in the order the machine sent them.
    pub fn compliance_drafts(&self) -> Result<Vec<ComplianceDraft>, String> {
        Self::typed::<DraftsResponse>(self.agent.get(self.url("/compliance/drafts")).call())
            .map(|r| r.drafts)
    }

    /// The repositories a questionnaire may be answered from.
    pub fn compliance_repos(&self) -> Result<Vec<String>, String> {
        Self::typed::<compliance::ReposResponse>(
            self.agent.get(self.url("/compliance/repos")).call(),
        )
        .map(|r| r.repos)
    }

    /// A questionnaire answered again from `repo`'s wiki; the machine answers the reopened draft. A `409` is a draft that is
    /// posting or posted.
    pub fn compliance_repo(&self, id: &str, repo: &str) -> Result<ComplianceDraft, String> {
        // Answering again runs a container pack: longer than the quick calls.
        Self::typed(
            self.slow
                .post(self.url(&format!(
                    "/compliance/drafts/{}/repo",
                    compliance::encode_id(id)
                )))
                .send_json(json!({ "repo": repo })),
        )
    }

    /// A tap on a draft: `approve`, `edit` or `ignore`; `body` carries the hash the person saw (and the text for an edit). The
    /// machine answers the draft as it is now. A `409` is a draft that changed since it was read.
    pub fn compliance_act(
        &self,
        id: &str,
        action: &str,
        body: Value,
    ) -> Result<ComplianceDraft, ActError> {
        // An approve can clone and push several wikis: longer than the quick calls.
        let reply = self
            .slow
            .post(self.url(&format!(
                "/compliance/drafts/{}/{action}",
                compliance::encode_id(id)
            )))
            .send_json(body);
        // A `409` is a stale hash unless the machine says the draft is not waiting (an older machine sends no code).
        let reply = match reply {
            Ok(r) if r.status().as_u16() == 409 => {
                return Err(match Self::coded(Ok(r)) {
                    Err((code, _)) if code == "draft_not_waiting" => ActError::NotWaiting,
                    _ => ActError::Stale,
                });
            }
            other => other,
        };
        Self::typed(reply).map_err(ActError::Failed)
    }

    /// `bump`, `promote` or `decline` on a backlog item.
    pub fn backlog_act(&self, id: &str, action: &str) -> Result<(), String> {
        Self::json(
            self.agent
                .post(self.url(&format!("/backlog/{id}/{action}")))
                .send_json(json!({})),
        )
        .map(|_| ())
    }

    /// A person's answer at Intake's dedup gate: `choice` is `duplicate`, `related` or `neither`, `of` ids the gate listed.
    pub fn answer_dedup(&self, id: &str, choice: &str, of: &[String]) -> Result<Task, String> {
        self.post(
            &format!("/tasks/{id}/dedup"),
            json!({ "choice": choice, "of": of }),
        )
    }

    /// The task is a duplicate of `into`: it closes, merged into it.
    pub fn merge_into(&self, id: &str, into: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/merge"), json!({ "into": into }))
    }

    /// Undoes a merge: the duplicate comes back as a new card (the answer).
    pub fn unmerge(&self, id: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/unmerge"), json!({}))
    }

    /// What a person gives Intake's context gate: a repository, a project or more text; the card is checked again.
    pub fn give_context(&self, id: &str, given: Value) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/context"), given)
    }

    /// The PR inbox as the machine last polled it.
    pub fn prs(&self) -> Result<PrSnapshot, String> {
        Self::typed(self.agent.get(self.url("/github/prs")).call())
    }

    /// Polls GitHub now and answers the fresh snapshot.
    pub fn refresh_prs(&self) -> Result<PrSnapshot, String> {
        Self::typed(
            self.slow
                .post(self.url("/github/prs/refresh"))
                .send_json(json!({})),
        )
    }

    /// Every open PR in the repos you can reach, as the machine last polled it.
    pub fn prs_all(&self) -> Result<PrSnapshot, ListError> {
        Self::typed_listed(self.agent.get(self.url("/github/prs/all")).call())
    }

    /// Asks the machine to poll every reachable repo. It starts the poll in the background and answers 202 at once with the list as it stands;
    /// the fresh list arrives as a `github.prs.all` event. An older machine answers once the poll is done.
    pub fn refresh_prs_all(&self) -> Result<PrSnapshot, ListError> {
        Self::typed_listed(
            self.slow
                .post(self.url("/github/prs/all/refresh"))
                .send_json(json!({})),
        )
    }

    /// `typed`, with the HTTP status kept in the error.
    fn typed_listed<T: DeserializeOwned>(reply: Reply) -> Result<T, ListError> {
        let status = reply.as_ref().ok().map(|r| r.status().as_u16());
        Self::typed(reply).map_err(|message| ListError { status, message })
    }

    /// Dispatches a PR task; answers the task the machine started.
    pub fn pr_action(&self, repo: &str, number: u64, action: PrAction) -> Result<Task, String> {
        self.post(
            &pr_path(repo, number, "actions"),
            json!({ "action": action.wire() }),
        )
    }

    /// Squash-merges a PR the machine shows as ready.
    pub fn merge_pr(&self, repo: &str, number: u64) -> Result<(), String> {
        Self::json(
            self.agent
                .post(self.url(&pr_path(repo, number, "merge")))
                .send_json(json!({})),
        )
        .map(|_| ())
    }

    /// Closes the PR without merging; its branch stays.
    pub fn close_pr(&self, repo: &str, number: u64) -> Result<(), String> {
        Self::json(
            self.agent
                .post(self.url(&pr_path(repo, number, "close")))
                .send_json(json!({})),
        )
        .map(|_| ())
    }

    /// Asks the machine to clone `owner/name` into `dest`; the next snapshot shows the checkout.
    pub fn clone_repo(&self, repo: &str, dest: &str) -> Result<(), String> {
        Self::json(
            self.agent
                .post(self.url("/github/clone"))
                .send_json(json!({ "repo": repo, "dest": dest })),
        )
        .map(|_| ())
    }

    /// The Slack inbox as the machine last polled it, watches included.
    pub fn slack(&self) -> Result<SlackSnapshot, String> {
        Self::typed(self.agent.get(self.url("/slack/items")).call())
    }

    /// Polls Slack now and answers the fresh snapshot.
    pub fn refresh_slack(&self) -> Result<SlackSnapshot, String> {
        Self::typed(
            self.slow
                .post(self.url("/slack/refresh"))
                .send_json(json!({})),
        )
    }

    /// `done`, `snoozedUntil`, `seen` or `priority` on one item; answers the item as the
    /// machine now has it, which the next snapshot repeats.
    pub fn patch_slack_item(&self, id: &str, patch: Value) -> Result<Value, String> {
        Self::json(
            self.agent
                .patch(self.url(&slack_item_path(id, "")))
                .send_json(patch),
        )
    }

    /// Posts `text` as you, in the item's thread (or channel). Nothing is added to it.
    /// Posts `text` in the item's thread as you; `nudge` has the machine prefix a mention of the item's author.
    /// `draft` is the id and hash of the waiting draft you were shown: with them the machine settles that draft, without them it only posts.
    pub fn slack_reply(
        &self,
        id: &str,
        text: &str,
        nudge: bool,
        draft: Option<(&str, &str)>,
    ) -> Result<(), String> {
        Self::json(
            self.agent
                .post(self.url(&slack_item_path(id, "/reply")))
                .send_json(slack_reply_body(text, nudge, draft)),
        )
        .map(|_| ())
    }

    /// What you say a thread is about: a stored answer (and a truth record), never a post. `target` is an id of the item's stored shortlist.
    pub fn slack_relation(
        &self,
        id: &str,
        relation: &str,
        target: Option<&str>,
    ) -> Result<crate::model::SlackItem, String> {
        let value = Self::json(
            self.agent
                .post(self.url(&slack_item_path(id, "/relation")))
                .send_json(json!({ "relation": relation, "target": target })),
        )?;
        serde_json::from_value(value).map_err(|e| e.to_string())
    }

    /// A Backlog ticket from the item; `repo_path` None leaves the repo to set later.
    pub fn slack_task(
        &self,
        id: &str,
        title: &str,
        repo_path: Option<&str>,
    ) -> Result<Task, String> {
        self.post(
            &slack_item_path(id, "/task"),
            json!({ "title": title, "repoPath": repo_path }),
        )
    }

    pub fn slack_watches(&self) -> Result<Vec<SlackWatch>, String> {
        Self::typed(self.agent.get(self.url("/slack/watches")).call())
    }

    /// `{kind, value, label?, channels?, priority?}`; answers the watch the machine stored.
    pub fn add_slack_watch(&self, input: Value) -> Result<SlackWatch, String> {
        Self::typed(self.agent.post(self.url("/slack/watches")).send_json(input))
    }

    /// `{label?, channels?, priority?, enabled?}`; answers the watch as it now is.
    pub fn patch_slack_watch(&self, id: &str, patch: Value) -> Result<SlackWatch, String> {
        Self::typed(
            self.agent
                .patch(self.url(&format!("/slack/watches/{}", urlencoding(id))))
                .send_json(patch),
        )
    }

    pub fn delete_slack_watch(&self, id: &str) -> Result<(), String> {
        Self::json(
            self.agent
                .delete(self.url(&format!("/slack/watches/{}", urlencoding(id))))
                .call(),
        )
        .map(|_| ())
    }

    /// How fast you answer, over `7d` or `30d`.
    pub fn slack_metrics(&self, since: &str) -> Result<SlackMetrics, String> {
        Self::typed(
            self.agent
                .get(self.url(&format!("/slack/metrics?since={since}")))
                .call(),
        )
    }

    /// The workspace's user groups, for the watch picker's `@` completions.
    pub fn slack_usergroups(&self) -> Result<Vec<SlackOption>, String> {
        Self::typed(self.agent.get(self.url("/slack/usergroups")).call())
    }

    /// The channels you are in, for the watch picker's `#` completions.
    pub fn slack_channels(&self) -> Result<Vec<SlackOption>, String> {
        Self::typed(self.agent.get(self.url("/slack/channels")).call())
    }

    /// Links an existing Jira issue to the ticket; answers the task with its `jira` set.
    pub fn link_jira(&self, id: &str, key: &str) -> Result<Task, String> {
        self.post(&format!("/tasks/{id}/jira"), json!({ "key": key }))
    }

    /// Drops the ticket's Jira link; the issue itself is not touched.
    pub fn unlink_jira(&self, id: &str) -> Result<Task, String> {
        Self::typed(
            self.agent
                .delete(self.url(&format!("/tasks/{id}/jira")))
                .call(),
        )
    }

    /// Creates a Jira issue from the ticket, in the repo's project or `project`, and links it.
    pub fn create_jira(&self, id: &str, project: Option<&str>) -> Result<Task, String> {
        let body = match project {
            Some(project) => json!({ "project": project }),
            None => json!({}),
        };
        self.post(&format!("/tasks/{id}/jira/create"), body)
    }

    /// Issues matching a key or free text, your open ones first.
    pub fn jira_search(&self, q: &str) -> Result<Vec<JiraIssueHit>, String> {
        Self::typed(
            self.agent
                .get(self.url(&format!("/jira/search?q={}", urlencoding(q))))
                .call(),
        )
    }

    /// Whether Jira is configured and reachable.
    pub fn jira_status(&self) -> Result<JiraStatus, String> {
        Self::typed(self.agent.get(self.url("/jira/status")).call())
    }
}

/// `/slack/items/<id><verb>`; the id carries `:` and `.`, so it travels percent-encoded.
/// The body of a Slack reply: the text, the nudge flag and, for a draft's tap, the draft's id and hash.
fn slack_reply_body(text: &str, nudge: bool, draft: Option<(&str, &str)>) -> Value {
    let mut body = json!({ "text": text, "nudge": nudge });
    if let Some((id, hash)) = draft {
        body["draftId"] = json!(id);
        body["draftHash"] = json!(hash);
    }
    body
}

fn slack_item_path(id: &str, verb: &str) -> String {
    format!("/slack/items/{}{verb}", urlencoding(id))
}

/// `/github/prs/<owner>/<name>/<number>/<verb>`.
fn pr_path(repo: &str, number: u64, verb: &str) -> String {
    format!("/github/prs/{repo}/{number}/{verb}")
}

/// `HARDNESS_MACHINE_URL` alone when set, else the dev machine, then the Docker one.
fn candidates(over: Option<String>) -> Vec<String> {
    match over {
        Some(url) => vec![url.trim_end_matches('/').to_string()],
        None => vec![DEV_URL.to_string(), DOCKER_URL.to_string()],
    }
}

/// The first candidate that answers, or the first one when none does.
fn pick(candidates: &[String], healthy: impl Fn(&str) -> bool) -> &str {
    candidates
        .iter()
        .find(|c| healthy(c))
        .unwrap_or(&candidates[0])
}

/// `MACHINE_API_TOKEN`, else `~/.config/hardness/machine-api-token`: the token the machine asks
/// for when it has one. Never shown.
fn api_token() -> Option<String> {
    token_from(env::var("MACHINE_API_TOKEN").ok(), env::var("HOME").ok())
}

fn token_from(var: Option<String>, home: Option<String>) -> Option<String> {
    let bare = |value: String| {
        Some(value.split_whitespace().collect::<String>()).filter(|v| !v.is_empty())
    };
    var.and_then(bare).or_else(|| {
        let path = std::path::Path::new(&home?)
            .join(".config")
            .join("hardness")
            .join("machine-api-token");
        std::fs::read_to_string(path).ok().and_then(bare)
    })
}

/// An agent's config, sending `Authorization: Bearer <token>` on every call when there is a token.
fn builder(token: &Option<String>) -> ConfigBuilder<AgentScope> {
    let config = Agent::config_builder();
    let Some(value) = token
        .as_ref()
        .and_then(|t| HeaderValue::from_str(&format!("Bearer {t}")).ok())
    else {
        return config;
    };
    config.middleware(
        move |mut request: ureq::http::Request<ureq::SendBody>,
              next: ureq::middleware::MiddlewareNext| {
            request.headers_mut().insert("authorization", value.clone());
            next.handle(request)
        },
    )
}

/// `pick` against the real `/health`; skips probing when there is only one candidate.
fn pick_up(candidates: &[String], token: &Option<String>) -> String {
    if candidates.len() == 1 {
        return candidates[0].clone();
    }
    // A machine with problems answers 503: it is up, and the one to talk to.
    let probe: Agent = builder(token)
        .http_status_as_error(false)
        .timeout_global(Some(PROBE_TIMEOUT))
        .build()
        .into();
    pick(candidates, |base| {
        probe
            .get(format!("{base}/health"))
            .call()
            .is_ok_and(|r| r.status().is_success() || r.status().as_u16() == 503)
    })
    .to_string()
}

/// Follows `/events` on a background thread, reconnecting while the machine is down. Each
/// (re)connect picks the machine again, so switching between `pnpm start` and `pnpm dev`
/// needs no restart. Stops once the receiving side is gone.
fn spawn_stream(
    shared: Arc<RwLock<String>>,
    candidates: Vec<String>,
    token: Option<String>,
    tx: Sender<Incoming>,
) {
    thread::spawn(move || {
        // No timeout: the stream stays open for as long as the board runs.
        let agent: Agent = builder(&token).http_status_as_error(false).build().into();
        loop {
            let base = pick_up(&candidates, &token);
            if let Ok(mut current) = shared.write() {
                current.clone_from(&base);
            }
            let report = match agent.get(format!("{base}/events")).call() {
                Ok(response) if response.status().is_success() => {
                    if tx.send(Incoming::Online).is_err() {
                        return;
                    }
                    if !follow(response, &tx) {
                        return;
                    }
                    "the event stream closed".to_string()
                }
                Ok(response) => format!("the machine answered {}", response.status()),
                Err(error) => error.to_string(),
            };
            if tx.send(Incoming::Offline(report)).is_err() {
                return;
            }
            thread::sleep(RECONNECT_EVERY);
        }
    });
}

/// One stream message, or `None` for events the board does not use. `task.metrics` is
/// ignored on purpose: the Floor view fetches its own 7d and 30d windows, and the pushed
/// snapshot does not say which window it covers. Unknown event types are never an error.
fn parse_stream_event(event: &str, data: &str) -> Option<StreamMessage> {
    match event {
        "task.updated" | "task.event" | "task.deleted" | "stage.started" | "task.closed"
        | "budget.alert" | "github.prs" | "github.prs.all" | "slack.items" | "task.shipped" => {
            serde_json::from_str(data).ok()
        }
        _ => None,
    }
}

/// Reads server-sent events until the stream ends. Returns false when the UI has gone away.
fn follow(response: Response<Body>, tx: &Sender<Incoming>) -> bool {
    let reader = BufReader::new(response.into_body().into_reader());
    let mut event = String::new();
    let mut data = String::new();
    for line in reader.lines() {
        let Ok(line) = line else {
            break;
        };
        if line.is_empty() {
            if let Some(message) = parse_stream_event(&event, &data)
                && tx.send(Incoming::Message(message)).is_err()
            {
                return false;
            }
            event.clear();
            data.clear();
        } else if let Some(value) = line.strip_prefix("event:") {
            event = value.trim().to_string();
        } else if let Some(value) = line.strip_prefix("data:") {
            data.push_str(value.trim_start());
        }
    }
    true
}

/// Percent-encodes a query value: paths carry `/` and spaces, nothing a URL may keep bare.
fn urlencoding(value: &str) -> String {
    let mut out = String::new();
    for byte in value.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

/// Who is deciding: `LUNA_APPROVER`, when it names someone.
fn approver() -> Option<String> {
    std::env::var("LUNA_APPROVER")
        .ok()
        .map(|name| name.trim().to_string())
        .filter(|name| !name.is_empty())
}

/// The body of `POST /tasks/:id/decision`; the approver rides along only when there is one.
fn decision_body(
    approve: bool,
    reason: Option<&str>,
    approver: Option<&str>,
    approval: Option<&str>,
) -> Value {
    let mut body =
        json!({ "decision": if approve { "approved" } else { "sent_back" }, "reason": reason });
    if let Some(name) = approver {
        body["approver"] = json!(name);
    }
    name_the_gate(&mut body, approval);
    body
}

/// The gate the person was looking at rides along when the board knows it; a body without it is the one an older machine takes.
fn name_the_gate(body: &mut Value, approval: Option<&str>) {
    if let Some(id) = approval.filter(|id| !id.is_empty()) {
        body["approval"] = json!(id);
    }
}

/// The body of an approval that may excuse criteria as untestable (`untestable` rides along only when there are some).
fn approval_body(untestable: &[String], approver: Option<&str>, approval: Option<&str>) -> Value {
    let mut body = decision_body(true, None, approver, approval);
    if !untestable.is_empty() {
        body["untestable"] = json!(untestable);
    }
    body
}

/// Why the machine refused a decision: the criteria with no scenario that nobody excused, or just its message.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Refused {
    CoverageGaps(Vec<String>),
    Other(String),
}

fn refusal_of(code: String, message: String, body: &Value) -> Refused {
    let gaps: Vec<String> = body["gaps"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|g| g.as_str().map(str::to_string))
        .collect();
    if code == "coverage_gaps" && !gaps.is_empty() {
        Refused::CoverageGaps(gaps)
    } else {
        Refused::Other(message)
    }
}

/// The body of an Evidence feedback: the fixed value, and the note only when there is one (trimmed, at most 500 characters, as the machine allows).
/// One path segment, percent-encoded: a finding id is the machine's, but a typed one is not trusted to keep a `/` or a `?` out of the URL.
fn path_segment(text: &str) -> String {
    text.bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.') {
                (b as char).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect()
}

fn dismiss_body(reason: Option<&str>) -> Value {
    match reason {
        Some(r) if !r.trim().is_empty() => json!({ "reason": r.trim() }),
        _ => json!({}),
    }
}

fn evidence_feedback_body(useful: bool, note: Option<&str>) -> Value {
    let mut body = json!({ "useful": useful });
    if let Some(text) = note.map(str::trim).filter(|t| !t.is_empty()) {
        body["note"] = json!(text.chars().take(500).collect::<String>());
    }
    body
}

/// The body of a rejection: `rejected` with its comment (the machine reads it as the reason), and the approver when there is one.
fn reject_body(comment: &str, approver: Option<&str>, approval: Option<&str>) -> Value {
    let mut body = json!({ "decision": "rejected", "reason": comment });
    if let Some(name) = approver {
        body["approver"] = json!(name);
    }
    name_the_gate(&mut body, approval);
    body
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_reply_carries_the_draft_id_and_hash_only_when_it_was_opened_on_a_draft() {
        assert_eq!(
            slack_reply_body("hi", false, Some(("d1", "abc"))),
            json!({ "text": "hi", "nudge": false, "draftId": "d1", "draftHash": "abc" })
        );
        assert_eq!(
            slack_reply_body("hi", true, None),
            json!({ "text": "hi", "nudge": true })
        );
    }

    #[test]
    fn a_decision_names_its_approver_when_there_is_one_and_stays_as_it_was_when_not() {
        assert_eq!(
            decision_body(true, None, None, None),
            json!({ "decision": "approved", "reason": null })
        );
        assert_eq!(
            decision_body(false, Some("split it"), Some("ana"), None),
            json!({ "decision": "sent_back", "reason": "split it", "approver": "ana" })
        );
    }

    #[test]
    fn a_decision_names_the_gate_it_answers_only_when_the_board_knows_it() {
        assert_eq!(
            decision_body(true, None, None, Some("g1")),
            json!({ "decision": "approved", "reason": null, "approval": "g1" })
        );
        assert_eq!(
            reject_body("no", Some("ana"), Some("g1")),
            json!({ "decision": "rejected", "reason": "no", "approver": "ana", "approval": "g1" })
        );
        assert_eq!(
            approval_body(&["C4".into()], None, Some("g1")),
            json!({ "decision": "approved", "reason": null, "untestable": ["C4"], "approval": "g1" })
        );
        let mut body = json!({ "decision": "approved" });
        name_the_gate(&mut body, None);
        name_the_gate(&mut body, Some(""));
        assert_eq!(body, json!({ "decision": "approved" }));
    }

    #[test]
    fn an_approval_excusing_criteria_carries_them_with_the_approver_and_none_when_there_are_none() {
        assert_eq!(
            approval_body(&[], None, None),
            json!({ "decision": "approved", "reason": null }),
            "a plain approval is the body it always was"
        );
        assert_eq!(
            approval_body(&["C4".into(), "C5".into()], Some("ana"), None),
            json!({ "decision": "approved", "reason": null, "approver": "ana", "untestable": ["C4", "C5"] })
        );
    }

    #[test]
    fn a_refusal_names_the_coverage_gaps_when_the_machine_says_409_coverage_gaps() {
        let gaps = json!({ "error": "coverage_gaps", "message": "C2 has no scenario", "gaps": ["C2", "C5"] });
        assert_eq!(
            refusal_of("coverage_gaps".into(), "C2 has no scenario".into(), &gaps),
            Refused::CoverageGaps(vec!["C2".into(), "C5".into()])
        );
        // Any other refusal, or one with no ids, is only its message.
        assert_eq!(
            refusal_of(
                "same_approver".into(),
                "ana already approved".into(),
                &json!({})
            ),
            Refused::Other("ana already approved".into())
        );
        assert_eq!(
            refusal_of(
                "coverage_gaps".into(),
                "no ids".into(),
                &json!({ "gaps": [] })
            ),
            Refused::Other("no ids".into())
        );
    }

    #[test]
    fn the_feedback_body_is_the_fixed_value_and_a_note_only_when_there_is_one() {
        assert_eq!(
            evidence_feedback_body(true, None),
            json!({ "useful": true })
        );
        assert_eq!(
            evidence_feedback_body(false, Some("too long")),
            json!({ "useful": false, "note": "too long" })
        );
        assert_eq!(
            evidence_feedback_body(false, Some("  ")),
            json!({ "useful": false })
        );
        assert_eq!(
            evidence_feedback_body(false, Some(&"x".repeat(900)))["note"]
                .as_str()
                .unwrap()
                .chars()
                .count(),
            500
        );
    }

    #[test]
    fn a_rejection_is_the_rejected_decision_with_its_comment_and_the_approver_when_there_is_one() {
        assert_eq!(
            reject_body("not now", None, None),
            json!({ "decision": "rejected", "reason": "not now" })
        );
        assert_eq!(
            reject_body("not now", Some("ana"), None),
            json!({ "decision": "rejected", "reason": "not now", "approver": "ana" })
        );
    }

    #[test]
    fn metrics_stream_events_are_ignored_not_errors() {
        assert!(
            parse_stream_event(
                "task.metrics",
                r#"{"type":"task.metrics","metrics":{"x":1}}"#
            )
            .is_none()
        );
        assert!(parse_stream_event("task.future", "not json").is_none());
        let deleted = parse_stream_event("task.deleted", r#"{"type":"task.deleted","id":"a"}"#);
        assert!(matches!(deleted, Some(StreamMessage::Deleted { .. })));
    }

    #[test]
    fn stage_started_and_task_closed_are_parsed_for_the_watch_tabs() {
        let started = parse_stream_event(
            "stage.started",
            r##"{"type":"stage.started","taskId":"t1","label":"#t1 Fix","cwd":"/wt","container":"c1"}"##,
        );
        assert!(matches!(
            started,
            Some(StreamMessage::StageStarted { ref task_id, ref container, .. }) if task_id == "t1" && container == "c1"
        ));
        let closed = parse_stream_event("task.closed", r#"{"type":"task.closed","id":"t1"}"#);
        assert!(matches!(closed, Some(StreamMessage::Closed { ref id }) if id == "t1"));
    }

    #[test]
    fn task_shipped_is_parsed_with_what_shipped() {
        let shipped = parse_stream_event(
            "task.shipped",
            r##"{"type":"task.shipped","shipped":{"id":"t1","title":"Export CSV","prUrl":"https://github.com/o/a/pull/7","number":7,"mergedSha":"9c1f0e2a","format":"video","howToVerify":null,"media":[{"kind":"video","label":"Walkthrough","url":"https://x/w.mp4"}],"at":"2026-11-04T12:00:00.000Z"}}"##,
        );
        assert!(matches!(
            shipped,
            Some(StreamMessage::TaskShipped { ref shipped }) if shipped.number == 7 && shipped.title == "Export CSV" && shipped.how_to_verify.is_none()
        ));
    }

    #[test]
    fn the_dev_machine_wins_over_the_docker_one() {
        let both = candidates(None);
        assert_eq!(both, vec![DEV_URL.to_string(), DOCKER_URL.to_string()]);
        assert_eq!(pick(&both, |_| true), DEV_URL);
        assert_eq!(pick(&both, |url| url == DOCKER_URL), DOCKER_URL);
    }

    #[test]
    fn with_nothing_up_the_dev_machine_is_assumed_and_an_override_is_the_only_candidate() {
        assert_eq!(pick(&candidates(None), |_| false), DEV_URL);
        assert_eq!(
            candidates(Some("http://box:9000/".into())),
            vec!["http://box:9000".to_string()]
        );
    }
}

#[cfg(test)]
mod token_tests {
    use std::{
        io::{BufRead, BufReader, Write},
        net::TcpListener,
        sync::mpsc,
    };

    use super::*;

    #[test]
    fn the_api_token_comes_from_the_environment_else_the_secrets_file_else_none() {
        let home = env::temp_dir().join(format!("board-token-{}", std::process::id()));
        let dir = home.join(".config").join("hardness");
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(
            token_from(None, Some(home.to_string_lossy().to_string())),
            None
        );
        std::fs::write(dir.join("machine-api-token"), "from-file\n").unwrap();
        assert_eq!(
            token_from(None, Some(home.to_string_lossy().to_string())).as_deref(),
            Some("from-file")
        );
        assert_eq!(
            token_from(
                Some(" from-env ".into()),
                Some(home.to_string_lossy().to_string())
            )
            .as_deref(),
            Some("from-env")
        );
        assert_eq!(
            token_from(
                Some(String::new()),
                Some(home.to_string_lossy().to_string())
            )
            .as_deref(),
            Some("from-file")
        );
        assert_eq!(token_from(None, None), None);
        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn every_call_carries_the_token_when_there_is_one() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let mut reader = BufReader::new(stream);
                let mut auth = None;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    if let Some(value) = line.to_lowercase().strip_prefix("authorization:") {
                        auth = Some(value.trim().to_string());
                    }
                }
                let _ = tx.send(auth);
                let _ = reader.into_inner().write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: 2\r\n\r\n[]");
            }
        });
        let machine = Machine::at_with_token(&format!("http://{addr}"), Some("s3cret".into()));
        machine.tasks().unwrap();
        assert_eq!(rx.recv().unwrap().as_deref(), Some("bearer s3cret"));
        Machine::at(&format!("http://{addr}")).tasks().unwrap();
        assert_eq!(rx.recv().unwrap(), None);
    }
}

#[cfg(test)]
mod unhealthy_tests {
    use std::{
        io::{BufRead, BufReader, Write},
        net::TcpListener,
    };

    use super::*;

    /// A machine whose `/health` answers 503 with its problems and its pool, as one without a GitHub token does.
    fn unhealthy_machine() -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let mut reader = BufReader::new(stream);
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                }
                let body = r#"{"ok":false,"problems":["no GitHub token"],"slots":{"max":3,"active":1,"draining":false}}"#;
                let reply = format!(
                    "HTTP/1.1 503 Service Unavailable\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{body}",
                    body.len()
                );
                let _ = reader.into_inner().write_all(reply.as_bytes());
            }
        });
        format!("http://{addr}")
    }

    #[test]
    fn a_machine_with_problems_still_shows_its_pool() {
        let machine = Machine::at(&unhealthy_machine());
        let health = machine.health().unwrap();
        assert!(!health.ok);
        assert_eq!((health.slots.max, health.slots.active), (3, 1));
    }

    #[test]
    fn a_machine_with_problems_is_still_the_one_that_is_up() {
        let base = unhealthy_machine();
        let candidates = vec!["http://127.0.0.1:1".to_string(), base.clone()];
        assert_eq!(pick_up(&candidates, &None), base);
    }
}

#[cfg(test)]
mod pr_tests {
    use super::*;

    #[test]
    fn the_pr_routes_are_built_from_the_repo_and_number() {
        assert_eq!(pr_path("o/a", 12, "merge"), "/github/prs/o/a/12/merge");
        assert_eq!(pr_path("o/a", 12, "actions"), "/github/prs/o/a/12/actions");
        let event = parse_stream_event(
            "github.prs",
            r#"{"type":"github.prs","snapshot":{"prs":[],"polledAt":null,"error":"x"}}"#,
        );
        assert!(
            matches!(event, Some(StreamMessage::Prs { ref snapshot }) if snapshot.error.as_deref() == Some("x"))
        );
    }

    #[test]
    fn the_every_repo_event_is_its_own_message_beside_the_inbox() {
        let event = parse_stream_event(
            "github.prs.all",
            r#"{"type":"github.prs.all","snapshot":{"prs":[],"polledAt":"2026-10-27T10:00:00Z","error":"y"}}"#,
        );
        assert!(
            matches!(event, Some(StreamMessage::PrsAll { ref snapshot }) if snapshot.error.as_deref() == Some("y")),
            "{event:?}"
        );
        let inbox = parse_stream_event(
            "github.prs",
            r#"{"type":"github.prs","snapshot":{"prs":[],"polledAt":null,"error":null}}"#,
        );
        assert!(matches!(inbox, Some(StreamMessage::Prs { .. })));
    }

    #[test]
    fn the_slack_routes_encode_the_item_id_and_the_stream_event_is_parsed() {
        assert_eq!(
            slack_item_path("C0123:1730112345.0001", ""),
            "/slack/items/C0123%3A1730112345.0001"
        );
        assert_eq!(
            slack_item_path("C0123:1.2", "/reply"),
            "/slack/items/C0123%3A1.2/reply"
        );
        let data = format!(
            r#"{{"type":"slack.items","snapshot":{}}}"#,
            crate::slack::fixtures::snapshot_json()
        );
        let event = parse_stream_event("slack.items", &data);
        assert!(
            matches!(event, Some(StreamMessage::Slack { ref snapshot }) if snapshot.items.len() == 3 && snapshot.socket == "connected")
        );
        let bare = parse_stream_event(
            "slack.items",
            r#"{"type":"slack.items","snapshot":{"items":[],"watches":[],"me":null,"polledAt":null,"error":null,"socket":"off"}}"#,
        );
        assert!(
            matches!(bare, Some(StreamMessage::Slack { ref snapshot }) if snapshot.items.is_empty())
        );
    }

    #[test]
    fn a_finding_id_travels_as_one_encoded_path_segment() {
        assert_eq!(path_segment("f-3_a.b"), "f-3_a.b");
        assert_eq!(path_segment("a/b?c d"), "a%2Fb%3Fc%20d");
        assert_eq!(dismiss_body(None), json!({}));
        assert_eq!(dismiss_body(Some(" no ")), json!({"reason":"no"}));
    }
}

#[cfg(test)]
mod refusal_tests {
    use std::{
        io::{BufRead, BufReader, Read, Write},
        net::TcpListener,
    };

    use super::*;

    #[test]
    fn promoting_a_blocked_item_returns_the_machine_s_refusal_with_what_blocks_it() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let mut reader = BufReader::new(stream);
                let mut length = 0usize;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    if let Some(value) = line.to_lowercase().strip_prefix("content-length:") {
                        length = value.trim().parse().unwrap_or(0);
                    }
                }
                let mut body = vec![0; length];
                let _ = reader.read_exact(&mut body);
                let json = r#"{"error":"not_schedulable","message":"this item waits for 1 dependency that is not there yet","blockedBy":[{"id":"c1","kind":"card","state":"unreadable"}]}"#;
                let _ = reader.into_inner().write_all(format!("HTTP/1.1 409 Conflict\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{json}", json.len()).as_bytes());
            }
        });
        let error = Machine::at(&format!("http://{addr}"))
            .backlog_act("item-1", "promote")
            .unwrap_err();
        assert_eq!(
            error,
            "this item waits for 1 dependency that is not there yet: c1 (unreadable)"
        );
    }

    #[test]
    fn the_economy_maps_a_404_to_the_off_message_and_a_400_to_the_machine_s_message() {
        use std::{
            io::{BufRead, BufReader, Read, Write},
            net::TcpListener,
            thread,
        };
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let mut reader = BufReader::new(stream);
                let mut first = String::new();
                let _ = reader.read_line(&mut first);
                let mut length = 0usize;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    if let Some(value) = line.to_lowercase().strip_prefix("content-length:") {
                        length = value.trim().parse().unwrap_or(0);
                    }
                }
                let mut body = vec![0; length];
                let _ = reader.read_exact(&mut body);
                let (status, json) = if first.contains("repo=%2Fno") {
                    ("404 Not Found", r#"{"error":"not_found"}"#)
                } else {
                    (
                        "400 Bad Request",
                        r#"{"error":"bad_request","message":"unknown repo"}"#,
                    )
                };
                let _ = reader.into_inner().write_all(format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{json}", json.len()).as_bytes());
            }
        });
        let machine = Machine::at(&format!("http://{addr}"));
        assert_eq!(
            machine.economy("/no").unwrap_err(),
            "the economy is off on this machine"
        );
        assert_eq!(machine.economy("/other").unwrap_err(), "unknown repo");
        assert_eq!(
            machine
                .economy_act("import", "/other", json!({}))
                .unwrap_err(),
            "unknown repo"
        );
    }
}

#[cfg(test)]
mod coverage_refusal_tests {
    use std::{
        io::{BufRead, BufReader, Read, Write},
        net::TcpListener,
        sync::mpsc,
    };

    use super::*;

    /// A machine that refuses a decision with `409 coverage_gaps` unless the body excuses C5, and says yes when it does. It sends each
    /// request's path and body down the channel.
    fn gap_machine() -> (Machine, mpsc::Receiver<(String, Value)>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let mut reader = BufReader::new(stream);
                let mut request = String::new();
                let mut length = 0usize;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    if let Some(value) = line.to_lowercase().strip_prefix("content-length:") {
                        length = value.trim().parse().unwrap_or(0);
                    }
                    request.push_str(&line);
                }
                let mut raw = vec![0; length];
                let _ = reader.read_exact(&mut raw);
                let body: Value = serde_json::from_slice(&raw).unwrap_or(Value::Null);
                let path = request.split_whitespace().nth(1).unwrap_or("").to_string();
                let excused = body["untestable"]
                    .as_array()
                    .is_some_and(|ids| ids.iter().any(|id| id == "C5"));
                let _ = tx.send((path, body));
                let (status, answer) = if excused {
                    (
                        "200 OK",
                        crate::testkit::task_json(
                            "aaaaaaaa1111",
                            "t",
                            "implementing",
                            "Build",
                            json!({}),
                        )
                        .to_string(),
                    )
                } else {
                    (
                        "409 Conflict",
                        r#"{"error":"coverage_gaps","message":"C5 has no scenario","gaps":["C5"]}"#
                            .to_string(),
                    )
                };
                let _ = reader.into_inner().write_all(
                    format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{answer}",
                        answer.len()
                    )
                    .as_bytes(),
                );
            }
        });
        (Machine::at(&format!("http://{addr}")), rx)
    }

    #[test]
    fn a_plain_approval_answered_409_coverage_gaps_comes_back_as_the_gaps() {
        let (machine, seen) = gap_machine();
        assert_eq!(
            machine
                .approve_excusing("aaaaaaaa1111", &[], None)
                .unwrap_err(),
            Refused::CoverageGaps(vec!["C5".into()])
        );
        let (path, body) = seen.recv().unwrap();
        assert_eq!(path, "/tasks/aaaaaaaa1111/decision");
        assert_eq!(body["decision"], "approved");
        assert!(body.get("untestable").is_none(), "{body}");
    }

    #[test]
    fn an_approval_excusing_the_gap_is_sent_with_untestable_and_goes_through() {
        let (machine, seen) = gap_machine();
        let task = machine
            .approve_excusing("aaaaaaaa1111", &["C5".to_string()], None)
            .unwrap();
        assert_eq!(task.state, "implementing");
        assert_eq!(seen.recv().unwrap().1["untestable"], json!(["C5"]));
    }
}

#[cfg(test)]
mod prs_all_tests {
    use std::{
        io::{BufRead, BufReader, Write},
        net::TcpListener,
        sync::mpsc,
        thread,
    };

    use super::*;

    /// A machine that answers every request with `status`, `content_type` and `body`, and sends each request line down the channel.
    fn machine_saying(
        status: &'static str,
        content_type: &'static str,
        body: &'static str,
    ) -> (Machine, mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let mut reader = BufReader::new(stream);
                let mut first = String::new();
                reader.read_line(&mut first).unwrap_or(0);
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                }
                let _ = tx.send(first.trim().to_string());
                let _ = reader.into_inner().write_all(
                    format!(
                        "HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{body}",
                        body.len()
                    )
                    .as_bytes(),
                );
            }
        });
        (Machine::at(&format!("http://{addr}")), rx)
    }

    #[test]
    fn a_decision_refused_stale_gate_comes_back_as_the_machines_words_and_raises_the_flag_once() {
        let (machine, _seen) = machine_saying(
            "409 Conflict",
            "application/json",
            r#"{"error":"stale_gate","message":"this stop was already answered; the card has a new one"}"#,
        );
        assert!(!machine.take_stale());
        assert_eq!(
            machine.decide("aaaaaaaa1111", true, None, Some("g1")).unwrap_err(),
            "this stop was already answered; the card has a new one"
        );
        assert!(machine.take_stale());
        assert!(!machine.take_stale(), "reading it clears it");
    }

    #[test]
    fn any_other_refusal_leaves_the_flag_down() {
        let (machine, _seen) = machine_saying(
            "409 Conflict",
            "application/json",
            r#"{"error":"same_approver","message":"ana already approved"}"#,
        );
        assert_eq!(
            machine.decide("aaaaaaaa1111", true, None, Some("g1")).unwrap_err(),
            "ana already approved"
        );
        assert!(!machine.take_stale());
    }

    #[test]
    fn a_refresh_answered_202_hands_back_the_list_as_it_stands() {
        let (machine, seen) = machine_saying(
            "202 Accepted",
            "application/json",
            r#"{"prs":[],"polledAt":"2026-10-27T10:00:00Z","error":null}"#,
        );
        let snapshot = machine.refresh_prs_all().unwrap();
        assert_eq!(snapshot.polled_at.as_deref(), Some("2026-10-27T10:00:00Z"));
        assert_eq!(
            seen.recv().unwrap(),
            "POST /github/prs/all/refresh HTTP/1.1"
        );
    }

    const DRAFT: &str = r#"{"id":"change_evidence:acme/api:2026-10","kind":"change_evidence","repo":"acme/api","title":"t","period":"2026-10","summary":"s","text":"x","status":"posted","hash":"0123456789abcdef","targets":[],"history":[],"createdAt":"a","updatedAt":"b"}"#;

    #[test]
    fn the_compliance_drafts_come_from_the_drafts_list() {
        let (machine, seen) = machine_saying(
            "200 OK",
            "application/json",
            Box::leak(format!(r#"{{"drafts":[{DRAFT}]}}"#).into_boxed_str()),
        );
        let drafts = machine.compliance_drafts().unwrap();
        assert_eq!(drafts[0].id, "change_evidence:acme/api:2026-10");
        assert_eq!(seen.recv().unwrap(), "GET /compliance/drafts HTTP/1.1");
    }

    #[test]
    fn a_tap_on_a_draft_names_its_id_as_one_encoded_segment_and_returns_the_draft() {
        let (machine, seen) = machine_saying("200 OK", "application/json", DRAFT);
        let draft = machine
            .compliance_act(
                "change_evidence:acme/api:2026-10",
                "approve",
                json!({"hash": "0123456789abcdef"}),
            )
            .unwrap();
        assert_eq!(draft.status, "posted");
        assert_eq!(
            seen.recv().unwrap(),
            "POST /compliance/drafts/change_evidence%3Aacme%2Fapi%3A2026-10/approve HTTP/1.1"
        );
    }

    #[test]
    fn a_409_on_a_tap_means_the_draft_changed_and_any_other_refusal_keeps_its_message() {
        let (machine, _) = machine_saying(
            "409 Conflict",
            "application/json",
            r#"{"error":"stale_hash","message":"the draft changed"}"#,
        );
        let stale = machine
            .compliance_act("a:b", "ignore", json!({"hash": "0123456789abcdef"}))
            .unwrap_err();
        assert_eq!(stale, crate::compliance::ActError::Stale);
        let (machine, _) = machine_saying(
            "502 Bad Gateway",
            "application/json",
            r#"{"error":"wiki","message":"the wiki is disabled"}"#,
        );
        let failed = machine
            .compliance_act("a:b", "approve", json!({"hash": "0123456789abcdef"}))
            .unwrap_err();
        assert_eq!(
            failed,
            crate::compliance::ActError::Failed("the wiki is disabled".into())
        );
    }

    #[test]
    fn a_409_names_a_stale_draft_or_one_that_is_not_waiting() {
        let (machine, _) = machine_saying(
            "409 Conflict",
            "application/json",
            r#"{"error":"stale_draft","message":"the draft changed"}"#,
        );
        let hash = json!({"hash": "0123456789abcdef"});
        assert_eq!(
            machine
                .compliance_act("a:b", "ignore", hash.clone())
                .unwrap_err(),
            crate::compliance::ActError::Stale
        );
        let (machine, _) = machine_saying(
            "409 Conflict",
            "application/json",
            r#"{"error":"draft_not_waiting","message":"posting"}"#,
        );
        assert_eq!(
            machine.compliance_act("a:b", "approve", hash).unwrap_err(),
            crate::compliance::ActError::NotWaiting
        );
    }

    #[test]
    fn a_404_is_told_apart_from_other_errors() {
        let (machine, _) = machine_saying("404 Not Found", "text/plain", "404 Not Found");
        let error = machine.refresh_prs_all().unwrap_err();
        assert!(error.not_found(), "{error}");
        let error = machine.prs_all().unwrap_err();
        assert!(error.not_found(), "{error}");
        let (machine, _) = machine_saying(
            "500 Internal Server Error",
            "application/json",
            r#"{"error":"boom","message":"GitHub is down"}"#,
        );
        let error = machine.refresh_prs_all().unwrap_err();
        assert!(!error.not_found());
        assert_eq!(error.to_string(), "GitHub is down");
    }

    #[test]
    fn an_unreachable_machine_is_not_a_404() {
        let error = crate::testkit::dead_machine()
            .refresh_prs_all()
            .unwrap_err();
        assert!(!error.not_found());
        assert!(error.to_string().contains("machine unreachable"), "{error}");
    }
}

#[cfg(test)]
mod hold_tests {
    use std::{
        io::{BufRead, BufReader, Read, Write},
        net::TcpListener,
        sync::mpsc,
    };

    use super::*;

    /// A machine that answers every call with `status` and `answer`, and sends each request's path and body down the channel.
    fn machine(
        status: &'static str,
        answer: &'static str,
    ) -> (Machine, mpsc::Receiver<(String, Value)>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let mut reader = BufReader::new(stream);
                let mut request = String::new();
                let mut length = 0usize;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    if let Some(value) = line.to_lowercase().strip_prefix("content-length:") {
                        length = value.trim().parse().unwrap_or(0);
                    }
                    request.push_str(&line);
                }
                let mut raw = vec![0; length];
                let _ = reader.read_exact(&mut raw);
                let body: Value = serde_json::from_slice(&raw).unwrap_or(Value::Null);
                let path = request.split_whitespace().nth(1).unwrap_or("").to_string();
                let _ = tx.send((path, body));
                let _ = reader.into_inner().write_all(
                    format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{answer}",
                        answer.len()
                    )
                    .as_bytes(),
                );
            }
        });
        (Machine::at(&format!("http://{addr}")), rx)
    }

    #[test]
    fn holding_and_releasing_post_the_flag_to_the_gate_hold_route() {
        let (machine, seen) = machine("200 OK", "{}");
        machine.hold_gate("aaaaaaaa1111", true).unwrap();
        assert_eq!(
            seen.recv().unwrap(),
            (
                "/tasks/aaaaaaaa1111/gate/hold".to_string(),
                json!({"hold": true})
            )
        );
        machine.hold_gate("aaaaaaaa1111", false).unwrap();
        assert_eq!(seen.recv().unwrap().1, json!({"hold": false}));
    }

    #[test]
    fn a_machine_that_does_not_know_the_route_answers_a_short_plain_error() {
        let (machine, _seen) = machine("404 Not Found", "<html>Cannot POST</html>");
        let error = machine.hold_gate("aaaaaaaa1111", true).unwrap_err();
        assert!(error.contains("does not know"), "{error}");
        assert!(error.len() < 80, "{error}");
    }

    #[test]
    fn a_refusal_carries_the_machines_own_message() {
        let (machine, _seen) = machine(
            "409 Conflict",
            r#"{"error":"not_escalated","message":"the card is not at a stop"}"#,
        );
        assert_eq!(
            machine.hold_gate("aaaaaaaa1111", true).unwrap_err(),
            "the card is not at a stop"
        );
    }
}
