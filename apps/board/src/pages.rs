//! The task view's first pages, one per job: Review at the plan gate, Now while a stage runs, Why it stopped,
//! Result, and the page of a gate that asks a question. Each is a main text and its reference groups.

use ratatui::text::{Line, Span};
use serde_json::Value;

use crate::{
    detail::{
        assumptions_group, card_group, checks_group, criteria_table, escalation_words, gate_blocks,
        gate_main_facts, gate_question, gate_ref_group, intake_gate_lines, map_group, muted,
        origin_lines, plain, pr_for, pr_url, record_group, run_error, ship_risk_is_high,
        slice_progress,
    },
    model::{
        Approval, PullRequest, Task, TaskDetail, criteria_summary, questions_of,
        settled_by_council_of,
    },
    reference::{Page, RefGroup},
    text::{self, ellipsis, truncate_middle},
    theme,
};

/// A heading line of a page: bold in the terminal's own colour.
fn title(text: &str) -> Line<'static> {
    Line::from(Span::styled(text.to_string(), theme::heading()))
}

/// `prefix` then `text` wrapped under itself: the first line starts with the prefix spans, the rest with as many spaces.
pub(crate) fn hanging(prefix: Vec<Span<'static>>, text: &str, width: usize) -> Vec<Line<'static>> {
    let used: usize = prefix.iter().map(|s| text::cells(&s.content)).sum();
    let parts = text::wrap(&plain(text), width.saturating_sub(used).max(10), 0);
    let mut out = Vec::new();
    for (i, part) in parts.into_iter().enumerate() {
        let lead = if i == 0 {
            prefix.clone()
        } else {
            vec![Span::raw(" ".repeat(used))]
        };
        let mut spans = lead;
        spans.push(Span::raw(part.trim_start().to_string()));
        out.push(Line::from(spans));
    }
    out
}

/// A flag line: `⚑ ` and the words, in the flag style, wrapped under the glyph.
fn flag_line(text: &str, width: usize) -> Vec<Line<'static>> {
    text::wrap(&plain(text), width.saturating_sub(2).max(10), 0)
        .into_iter()
        .enumerate()
        .map(|(i, part)| {
            Line::from(Span::styled(
                format!("{}{}", if i == 0 { "⚑ " } else { "  " }, part.trim_start()),
                theme::flag(),
            ))
        })
        .collect()
}

fn strings(value: &Value) -> Vec<String> {
    value
        .as_array()
        .map(|a| a.iter().filter_map(|v| v.as_str().map(plain)).collect())
        .unwrap_or_default()
}

/// How many flags the page itself shows; the rest are in the `Flags` reference group.
const FLAGS_SHOWN: usize = 5;

/// Trimmed, spaces collapsed, lower case: how two flags are compared.
fn normal(text: &str) -> String {
    text.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

/// One flag before it is drawn: its words, the criterion id when it is only the id's own line, the check's name when it is a bare name.
struct Flag {
    text: String,
    id: Option<String>,
    check: Option<String>,
}

impl Flag {
    fn said(text: impl Into<String>) -> Flag {
        Flag {
            text: text.into(),
            id: None,
            check: None,
        }
    }
}

/// Whether `id` stands in `text` as a word of its own (`C4` in `C4 has no scenario`, not in `C40`).
fn names(text: &str, id: &str) -> bool {
    text.split(|c: char| !c.is_alphanumeric())
        .any(|word| word == id)
}

/// What the machine found wrong with this plan, each distinct finding once, in a fixed order: the plan check's issues, criteria with no
/// scenario, criteria excused as untestable, a raised or overridden risk, a stale code map, the other sentences the machine flagged
/// (size, kept whole, owners, replan), a bare check name when nothing says more, the triage fields to correct. The machine writes
/// sentences into `flagged`, so a sentence is printed as it is; only a bare check name becomes `<name> check flagged`.
fn machine_flags(approval: &Approval, rows: &[(String, String)]) -> Vec<String> {
    let r = &approval.requested;
    let text_of = |id: &str| rows.iter().find(|(i, _)| i == id).map(|(_, t)| t.clone());
    let report = &r["coverageReport"];
    let untestable = strings(&report["untestable"]);
    let mut all: Vec<Flag> = Vec::new();
    let issues = strings(&r["planIssues"]);
    all.extend(issues.iter().map(|i| Flag::said(format!("plan: {i}"))));
    for id in strings(&report["gaps"])
        .into_iter()
        .filter(|g| !untestable.contains(g))
    {
        let said = text_of(&id).map_or(format!("coverage: {id} has no scenario"), |t| {
            format!("coverage: {id} has no scenario: {t}")
        });
        all.push(Flag {
            text: said,
            id: Some(id),
            check: None,
        });
    }
    all.extend(strings(&report["open"]).into_iter().map(|n| {
        Flag::said(if n.starts_with("coverage") {
            n
        } else {
            format!("coverage: {n}")
        })
    }));
    for id in untestable {
        let said = text_of(&id).map_or(format!("coverage: {id} excused as untestable"), |t| {
            format!("coverage: {id} excused as untestable: {t}")
        });
        all.push(Flag {
            text: said,
            id: Some(id),
            check: None,
        });
    }
    if let Some(line) = approval.risk_raised_line() {
        all.push(Flag::said(format!("risk raised: {}", plain(&line))));
    }
    if let Some(line) = approval.risk_override_line() {
        all.push(Flag::said(plain(&line)));
    }
    let stale = r["map"]["stale"].as_bool() == Some(true);
    if stale {
        let behind = r["map"]["behind"]
            .as_u64()
            .map_or("many".to_string(), |n| n.to_string());
        all.push(Flag::said(format!(
            "the code map's graph is {behind} commits behind the default branch"
        )));
    }
    let named: Vec<String> = r["flagged"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .filter(|f| !f.starts_with("triage."))
        .map(plain)
        .collect();
    let mut checks: Vec<(String, bool)> = approval
        .checks()
        .into_iter()
        .filter(|(_, v)| matches!(v.as_str(), "flag" | "ask"))
        .map(|(n, v)| (n, v == "ask"))
        .collect();
    for name in named {
        match name.as_str() {
            "coverage" | "plan" | "risk" => {
                if !checks.iter().any(|(n, _)| *n == name) {
                    checks.push((name, false));
                }
            }
            // The stale map has its own sentence above; a plan outside the map is what the plan check's issue says in full.
            "map stale" if stale => {}
            // `council.<member>`: that member's findings were left open after the last round.
            _ if name.starts_with("council.") => all.push(Flag::said(format!(
                "council: {} has findings open",
                &name["council.".len()..]
            ))),
            "plan outside map" if issues.iter().any(|i| i.contains("code map")) => {}
            _ => all.push(Flag::said(name)),
        }
    }
    for (name, unsure) in checks {
        let said = if unsure {
            format!("{name} check is unsure")
        } else {
            format!("{name} check flagged")
        };
        all.push(Flag {
            text: said,
            id: None,
            check: Some(name),
        });
    }
    for field in r["flagged"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .filter_map(|f| f.strip_prefix("triage."))
    {
        if field == "council" {
            all.push(Flag::said(
                "questions answered by the council, not a person · read them below".to_string(),
            ));
            continue;
        }
        all.push(Flag::said(format!(
            "triage {} flagged · T corrects the record",
            plain(field)
        )));
    }

    let normals: Vec<String> = all.iter().map(|f| normal(&f.text)).collect();
    let mut out = Vec::new();
    for (i, flag) in all.iter().enumerate() {
        let key = normals[i].as_str();
        // The same words twice: the one a fuller finding wrote, then the earlier, stays.
        let twice = (0..all.len()).any(|j| {
            j != i && normals[j] == key && (all[j].id.is_some(), j) < (flag.id.is_some(), i)
        });
        // An id's own line goes when a fuller flag names the id; a bare check name goes when a flag of that check says more; a phrase
        // goes when a longer flag begins with it and a colon (`over the size limit` before `over the size limit: kept whole …`).
        let by_id = flag.id.as_deref().is_some_and(|id| {
            all.iter()
                .enumerate()
                .any(|(j, o)| j != i && o.id.is_none() && names(&o.text, id))
        });
        let by_check = flag
            .check
            .as_deref()
            .is_some_and(|c| normals.iter().any(|n| n.starts_with(&format!("{c}:"))));
        let by_head = normals.iter().enumerate().any(|(j, n)| {
            j != i && n.len() > key.len() && n.starts_with(key) && n[key.len()..].starts_with(':')
        });
        if !(twice || by_id || by_check || by_head) {
            out.push(flag.text.clone());
        }
    }
    out
}

/// The council's section of the Review page: `Council: passed` or `Council: N finding(s) open`, then one line per turn (member, round,
/// summary) with its findings indented under it. Empty when the plan had no council. The open findings are those of each member's last turn.
fn council_section(r: &Value, width: usize) -> Vec<Line<'static>> {
    let council = &r["council"];
    let Some(turns) = council["transcript"].as_array() else {
        return Vec::new();
    };
    let open: usize = ["security", "second"]
        .iter()
        .filter_map(|m| turns.iter().rfind(|t| t["member"].as_str() == Some(m)))
        .map(|t| t["findings"].as_array().map_or(0, Vec::len))
        .sum();
    let silent = turns.iter().any(|t| {
        t["summary"]
            .as_str()
            .is_some_and(|s| s.starts_with("did not answer"))
    });
    let head = if council["passed"].as_bool() == Some(true) {
        "Council: passed".to_string()
    } else if silent {
        "Council: a member did not answer".to_string()
    } else {
        format!("Council: {open} finding(s) open")
    };
    let mut out = vec![title(&head)];
    for t in turns {
        let said = format!(
            "{} · round {} · {}",
            t["member"].as_str().unwrap_or("?"),
            t["round"].as_u64().unwrap_or(0),
            t["summary"].as_str().unwrap_or("")
        );
        out.extend(hanging(vec![Span::raw("  ")], &said, width));
        for f in t["findings"].as_array().into_iter().flatten() {
            if let Some(name) = f["title"].as_str() {
                out.extend(hanging(vec![Span::raw("    ")], name, width));
            }
        }
    }
    out
}

/// What the question council answered before this plan was written: question, answer, confidence when it is kept, and the places it read.
fn settled_section(approval: &Approval, width: usize) -> Vec<Line<'static>> {
    let settled = settled_by_council_of(approval);
    if settled.is_empty() {
        return Vec::new();
    }
    let mut out = vec![title("Settled by the council")];
    for (question, answer, confidence, evidence) in settled {
        let said = if confidence > 0.0 {
            format!("{question} {answer} ({confidence:.2})")
        } else {
            format!("{question} {answer}")
        };
        out.extend(hanging(
            vec![Span::raw("  "), Span::styled("- ", theme::label())],
            &said,
            width,
        ));
        if !evidence.is_empty() {
            out.push(Line::from(Span::styled(
                format!("    evidence: {}", plain(&evidence.join(", "))),
                theme::dim(),
            )));
        }
    }
    out
}

/// The planner's own notes (`plan.flags`): the model's words, not the machine's findings; none that the machine says as well.
fn planner_notes(approval: &Approval, said: &[String]) -> Vec<String> {
    let said: Vec<String> = said.iter().map(|s| normal(s)).collect();
    let mut seen: Vec<String> = Vec::new();
    strings(&approval.requested["plan"]["flags"])
        .into_iter()
        .filter(|n| {
            let key = normal(n);
            let keep =
                !key.is_empty() && !seen.contains(&key) && !said.iter().any(|s| s.ends_with(&key));
            seen.push(key);
            keep
        })
        .collect()
}

/// The flag block of the Review page: at most `FLAGS_SHOWN` flags, then how many are shown of how many.
fn flag_block(flags: &[String], width: usize) -> Vec<Line<'static>> {
    let mut out: Vec<Line<'static>> = flags
        .iter()
        .take(FLAGS_SHOWN)
        .flat_map(|f| flag_line(f, width))
        .collect();
    if flags.len() > FLAGS_SHOWN {
        out.extend(flag_line(
            &format!(
                "{FLAGS_SHOWN} of {} shown · tab opens the rest",
                flags.len()
            ),
            width,
        ));
    }
    out
}

/// One of the plan's scenarios, read off the gate's cases.
pub(crate) struct Scenario {
    pub id: String,
    pub kind: String,
    pub layer: String,
    pub title: String,
    pub approach: String,
    pub criterion: Option<String>,
    /// The id of the criterion it proves, as the machine ties them.
    pub criterion_ref: Option<String>,
}

impl Scenario {
    /// `S1 happy · unit`
    pub(crate) fn tag(&self) -> String {
        let mut tag = format!("{} {}", self.id, self.kind);
        if !self.layer.is_empty() {
            tag.push_str(&format!(" · {}", self.layer));
        }
        tag
    }
}

pub(crate) fn scenarios(detail: Option<&TaskDetail>) -> Vec<Scenario> {
    let Some(gate) = detail.and_then(TaskDetail::cases_approval) else {
        return Vec::new();
    };
    gate.requested["cases"]
        .as_array()
        .into_iter()
        .flatten()
        .enumerate()
        .filter_map(|(i, c)| {
            Some(Scenario {
                id: c["id"].as_str().map_or(format!("S{}", i + 1), plain),
                kind: c["type"].as_str().map_or("happy".to_string(), plain),
                layer: c["layer"].as_str().map(plain).unwrap_or_default(),
                title: plain(c["title"].as_str()?),
                approach: c["approach"]
                    .as_str()
                    .or_else(|| c["test"].as_str())
                    .map(plain)
                    .unwrap_or_default(),
                criterion: c["criterion"].as_str().map(str::to_string),
                criterion_ref: c["criterion_ref"].as_str().map(str::to_string),
            })
        })
        .collect()
}

/// The criteria with their ids: the plan's own (`plan.acceptance_criteria`, `C1`…), else the gate's list numbered in order.
pub(crate) fn criteria(approval: &Approval, task: &Task) -> Vec<(String, String)> {
    let planned: Vec<(String, String)> = approval.requested["plan"]["acceptance_criteria"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|c| Some((c["id"].as_str().map(plain)?, plain(c["text"].as_str()?))))
        .collect();
    if !planned.is_empty() {
        return planned;
    }
    let listed = strings(&approval.requested["criteria"]);
    let listed = if listed.is_empty() {
        task.criteria.iter().map(|c| plain(c)).collect()
    } else {
        listed
    };
    listed
        .into_iter()
        .enumerate()
        .map(|(i, text)| (format!("C{}", i + 1), text))
        .collect()
}

/// The criteria of a plan gate that still waits for you, with no scenario naming them and nobody excusing them (id, text): the ones the
/// machine would refuse an approval over (`409 coverage_gaps`). Empty at a decided gate, at a gate triage opened (reply, archive, split)
/// and when the report has no gaps.
pub(crate) fn open_coverage_gaps(approval: &Approval, task: &Task) -> Vec<(String, String)> {
    if approval.decision.is_some() || approval.outcome().is_some() {
        return Vec::new();
    }
    let report = &approval.requested["coverageReport"];
    let excused = strings(&report["untestable"]);
    let rows = criteria(approval, task);
    strings(&report["gaps"])
        .into_iter()
        .filter(|id| !excused.contains(id))
        .map(|id| {
            let text = rows
                .iter()
                .find(|(i, _)| *i == id)
                .map(|(_, t)| t.clone())
                .unwrap_or_default();
            (id, text)
        })
        .collect()
}

/// The plan's steps: number, description, and what it touches. Falls back to the gate's slices.
fn steps(approval: &Approval, width: usize) -> Vec<Line<'static>> {
    let r = &approval.requested;
    let items = match r["plan"]["steps"].as_array().filter(|a| !a.is_empty()) {
        Some(steps) => steps,
        None => match r["slices"].as_array() {
            Some(slices) => slices,
            None => return Vec::new(),
        },
    };
    let mut out = vec![title("Steps")];
    // RFC 0014: how many of the steps can be built apart, when more than one group.
    let groups = &r["groups"];
    if let (Some(count), Some(largest)) = (groups["count"].as_u64(), groups["largest"].as_u64())
        && count > 1
    {
        out.push(Line::from(Span::styled(
            format!("  {count} independent groups, largest {largest} steps"),
            theme::dim(),
        )));
    }
    for (i, step) in items.iter().enumerate() {
        let Some(text) = step["description"]
            .as_str()
            .or_else(|| step["title"].as_str())
        else {
            continue;
        };
        let number = format!("  {:<3}", i + 1);
        out.extend(hanging(
            vec![Span::styled(number, theme::label())],
            text,
            width,
        ));
        let mut files: Vec<String> = Vec::new();
        for file in ["files", "touchpoints"]
            .iter()
            .flat_map(|k| strings(&step[*k]))
        {
            if !files.contains(&file) {
                files.push(file);
            }
        }
        let shown: Vec<String> = files
            .iter()
            .take(2)
            .map(|f| truncate_middle(f, 36))
            .collect();
        let mut meta = Vec::new();
        if let Some(loc) = step["est_loc"].as_u64() {
            meta.push(format!("~{loc} lines"));
        }
        if !shown.is_empty() {
            meta.push(format!(
                "{}{}",
                shown.join(", "),
                if files.len() > 2 {
                    format!(" +{}", files.len() - 2)
                } else {
                    String::new()
                }
            ));
        }
        if !meta.is_empty() {
            out.push(Line::from(Span::styled(
                format!(
                    "     {}",
                    ellipsis(&meta.join(" · "), width.saturating_sub(5))
                ),
                theme::dim(),
            )));
        }
    }
    out
}

/// A short block with a title: nothing when `text` is empty.
fn block(name: &str, text: &str, width: usize) -> Vec<Line<'static>> {
    if text.trim().is_empty() {
        return Vec::new();
    }
    let mut out = vec![Line::default(), title(name)];
    out.extend(text::markdown(text, width, 2));
    out
}

/// The plan's decision material, the same on the Review page and in the Plan section after the gate: the brief, each criterion once
/// with its id, the steps with their size and files, rollback, out of scope and migration. With `with_scenarios` each criterion lists
/// the scenarios that prove it; when it has more than two they go to the second value, `(criterion id, "tag  title")`, for a reference group.
pub(crate) fn plan_material(
    task: &Task,
    approval: &Approval,
    detail: Option<&TaskDetail>,
    width: usize,
    with_scenarios: bool,
) -> (Vec<Line<'static>>, Vec<(String, String)>) {
    let r = &approval.requested;
    let mut main = vec![title("Brief")];
    match r["brief"].as_str().filter(|b| !b.trim().is_empty()) {
        Some(brief) => main.extend(text::markdown(brief, width, 2)),
        None => main.push(muted("  (none)".into())),
    }

    let all = if with_scenarios {
        scenarios(detail)
    } else {
        Vec::new()
    };
    let mut long: Vec<(String, String)> = Vec::new();
    let rows = criteria(approval, task);
    if !rows.is_empty() {
        main.extend([Line::default(), title("Criteria")]);
    }
    for (id, text) in &rows {
        main.extend(hanging(
            vec![
                Span::raw("  "),
                Span::styled(format!("{id:<4}"), theme::label()),
            ],
            text,
            width,
        ));
        if !with_scenarios {
            continue;
        }
        // The machine ties a scenario to its criterion by id; a scenario with no ref belongs to the criterion whose text it carries.
        let mine: Vec<&Scenario> = all
            .iter()
            .filter(|s| match &s.criterion_ref {
                Some(reference) => reference == id,
                None => s
                    .criterion
                    .as_deref()
                    .is_some_and(|c| normal(&plain(c)) == normal(text)),
            })
            .collect();
        let indent = Span::raw("      ");
        match mine.len() {
            0 => main.push(Line::from(vec![
                indent,
                Span::styled("⚑ no scenario", theme::flag()),
            ])),
            1..=2 => {
                for s in &mine {
                    main.extend(hanging(
                        vec![
                            indent.clone(),
                            Span::styled(format!("{}  ", s.tag()), theme::label()),
                        ],
                        &s.title,
                        width,
                    ));
                }
            }
            n => {
                main.push(Line::from(vec![
                    indent,
                    Span::styled(format!("✓ {n} scenarios"), theme::label()),
                ]));
                long.extend(
                    mine.into_iter()
                        .map(|s| (id.clone(), format!("{}  {}", s.tag(), s.title))),
                );
            }
        }
    }

    let steps = steps(approval, width);
    if !steps.is_empty() {
        main.push(Line::default());
        main.extend(steps);
    }
    let rollback = r["rollback"]
        .as_str()
        .or_else(|| r["plan"]["rollback"].as_str())
        .unwrap_or_default();
    main.extend(block("Rollback", rollback, width));
    let out_of_scope = strings(&r["plan"]["out_of_scope"]);
    if !out_of_scope.is_empty() {
        main.extend(block(
            "Out of scope",
            &out_of_scope
                .iter()
                .map(|i| format!("- {i}"))
                .collect::<Vec<_>>()
                .join("\n"),
            width,
        ));
    }
    main.extend(block(
        "Migration",
        r["plan"]["migration"]
            .as_str()
            .or_else(|| r["migration"].as_str())
            .unwrap_or_default(),
        width,
    ));
    (main, long)
}

/// What a narrow test change altered, for the plan gate it reopens: the implementer's reason, the tests named, each scenario before and after,
/// and a line saying the rest is as approved. Nothing when the gate carries no `testChange` (every other plan gate).
fn test_change_section(r: &serde_json::Value, width: usize) -> Vec<Line<'static>> {
    let change = &r["testChange"];
    let Some(scenarios) = change["scenarios"].as_array().filter(|s| !s.is_empty()) else {
        return Vec::new();
    };
    let mut out = vec![title("What changed")];
    if let Some(reason) = change["reason"].as_str().filter(|t| !t.trim().is_empty()) {
        out.extend(hanging(
            vec![Span::styled(format!("{:<8}", "Why"), theme::label())],
            reason,
            width,
        ));
    }
    let tests = strings(&change["tests"]);
    if !tests.is_empty() {
        out.extend(hanging(
            vec![Span::styled(format!("{:<8}", "Tests"), theme::label())],
            &tests.join(", "),
            width,
        ));
    }
    for scenario in scenarios {
        out.push(Line::default());
        out.push(Line::from(Span::styled(
            format!("  {}", plain(scenario["id"].as_str().unwrap_or("?"))),
            theme::label(),
        )));
        out.extend(hanging(
            vec![Span::raw("    "), Span::styled("was  ", theme::label())],
            scenario["before"].as_str().unwrap_or(""),
            width,
        ));
        for after in strings(&scenario["after"]) {
            out.extend(hanging(
                vec![Span::raw("    "), Span::styled("now  ", theme::label())],
                &after,
                width,
            ));
        }
    }
    if let Some(n) = change["unchanged"].as_u64() {
        out.push(Line::default());
        out.push(muted(format!(
            "  {n} other {}, every step and every id are as approved",
            if n == 1 { "scenario" } else { "scenarios" }
        )));
    }
    out
}

/// The plan gate's page: what to look at first (flags), then the decision material (brief, criteria with their scenarios, steps, rollback),
/// with the triage record, risk, checks, code map, assumptions and the card's facts as reference.
pub(crate) fn review_page(
    task: &Task,
    detail: Option<&TaskDetail>,
    width: usize,
    ref_width: usize,
) -> Page {
    let Some(d) = detail else {
        return Page::of(vec![
            title("Review"),
            Line::default(),
            muted("  loading…".into()),
        ]);
    };
    let Some(approval) = d.latest_approval("awaiting_approval") else {
        return Page::of(vec![
            title("Review"),
            Line::default(),
            muted("  no plan yet: triage and the planner write one once the ticket starts".into()),
        ]);
    };
    let r = &approval.requested;
    let rows = criteria(approval, task);
    let machine = machine_flags(approval, &rows);
    // A test change reopens the plan gate with only what changed up front; the plan below is as it was approved.
    let mut main = test_change_section(r, width);
    let flags = flag_block(&machine, width);
    if !main.is_empty() && !flags.is_empty() {
        main.push(Line::default());
    }
    main.extend(flags);
    let notes = planner_notes(approval, &machine);
    if !notes.is_empty() {
        if !main.is_empty() {
            main.push(Line::default());
        }
        main.push(title("Planner notes"));
        for note in &notes {
            main.extend(hanging(vec![Span::raw("  · ")], note, width));
        }
    }
    let settled = settled_section(approval, width);
    if !settled.is_empty() {
        if !main.is_empty() {
            main.push(Line::default());
        }
        main.extend(settled);
    }
    let council = council_section(r, width);
    if !council.is_empty() {
        if !main.is_empty() {
            main.push(Line::default());
        }
        main.extend(council);
    }
    // What this gate is really asking when it is not the plan itself: a split, a reply, an archive.
    let ask = gate_main_facts(approval);
    if let Some(reply) = approval.reply() {
        main.extend(block(
            "Reply (a posts it where the ticket came from and closes it)",
            &reply,
            width,
        ));
    }
    if approval.outcome() == Some("archive") {
        main.extend(block(
            "Archive (a archives the ticket)",
            &approval
                .archive_reason()
                .unwrap_or_else(|| "no reason given".into()),
            width,
        ));
    }
    if !ask.is_empty() {
        if !main.is_empty() {
            main.push(Line::default());
        }
        main.extend(ask);
    }
    if !main.is_empty() {
        main.push(Line::default());
    }
    let (material, long) = plan_material(task, approval, detail, width, true);
    main.extend(material);
    if approval.names_needed() > 1 || approval.rule_line().is_some() {
        let given = approval.approvers();
        let names = if given.is_empty() {
            String::new()
        } else {
            format!(" ({})", plain(&given.join(", ")))
        };
        main.push(Line::default());
        main.push(Line::from(vec![
            Span::styled(format!("{:<11}", "Approvals"), theme::label()),
            Span::raw(format!(
                "{} of {} given{names}",
                given.len(),
                approval.names_needed()
            )),
        ]));
    }

    let mut groups = Vec::new();
    if machine.len() > FLAGS_SHOWN {
        let lines = machine
            .iter()
            .flat_map(|f| flag_line(f, ref_width))
            .collect();
        groups.push(RefGroup::new(
            "flags",
            "Flags",
            format!("{} flags", machine.len()),
            lines,
        ));
    }
    groups.extend(gate_ref_group(approval, ref_width));
    groups.extend(record_group(task, r, ref_width));
    groups.extend(checks_group(approval));
    if !long.is_empty() {
        let lines: Vec<Line<'static>> = long
            .iter()
            .map(|(id, text)| {
                Line::from(vec![
                    Span::styled(format!("{id:<4}"), theme::label()),
                    Span::raw(ellipsis(text, ref_width.saturating_sub(4))),
                ])
            })
            .collect();
        groups.push(RefGroup::new(
            "scenarios",
            "Scenarios",
            format!("{} listed", long.len()),
            lines,
        ));
    }
    groups.extend(map_group(r, ref_width));
    groups.extend(assumptions_group(r, ref_width));
    groups.push(card_group(
        task,
        detail,
        ref_width,
        crate::model::now_secs(),
    ));
    Page { main, groups }
}

/// `52k`, `1.5k`, `640`.
fn thousands(n: u64) -> String {
    match n {
        0..=999 => n.to_string(),
        _ if n.is_multiple_of(1000) => format!("{}k", n / 1000),
        _ => format!("{:.1}k", n as f64 / 1000.0),
    }
}

/// `7.5` or `45`.
fn number(n: f64) -> String {
    if n.fract() == 0.0 {
        format!("{n:.0}")
    } else {
        format!("{n:.1}")
    }
}

/// `iterations ████░░░░░░ 4 of 12`: a ten-cell bar of `used` against `max`, in the flag style from 80%.
fn budget_row(label: &str, used: f64, max: f64, text: String) -> Line<'static> {
    let share = if max > 0.0 {
        (used / max).clamp(0.0, 1.0)
    } else {
        0.0
    };
    let filled = (share * 10.0).round() as usize;
    let style = if share >= 0.8 {
        theme::flag()
    } else {
        theme::text()
    };
    Line::from(vec![
        Span::styled(format!("  {label:<10} "), theme::label()),
        Span::styled(
            format!("{}{}", "█".repeat(filled), "░".repeat(10 - filled)),
            style,
        ),
        Span::styled(format!(" {text}"), style),
    ])
}

/// A running card: the stage and step, the slices, the budget against its limits, the checkpoint and the latest activity, then the
/// criteria. The board holds a run's transcript only in the watch pane, so the last lines here are the activity log's.
pub(crate) fn now_page(
    task: &Task,
    detail: Option<&TaskDetail>,
    width: usize,
    ref_width: usize,
    now: u64,
) -> Page {
    let mut main = Vec::new();
    let run = detail.and_then(|d| d.stage_runs.iter().rev().find(|r| r.status == "running"));
    let mut parts =
        vec![task.status_label() + &run.map(|r| format!(" #{}", r.attempt)).unwrap_or_default()];
    parts.extend(slice_progress(detail));
    parts.extend(
        detail
            .and_then(TaskDetail::running_engine)
            .map(|e| format!("on {}", plain(e))),
    );
    main.push(Line::from(vec![
        Span::styled(format!("{:<11}", "Stage"), theme::label()),
        Span::styled(parts.join(" · "), theme::heading()),
    ]));
    let Some(d) = detail else {
        return Page::of(main);
    };
    if let Some(p) = &d.build_progress {
        main.extend([Line::default(), title("Build")]);
        for s in &p.scenarios {
            let (glyph, style) = if s.state == "green" {
                ("●", theme::done())
            } else {
                ("○", theme::label())
            };
            main.push(Line::from(vec![
                Span::styled(format!("  {glyph} "), style),
                Span::raw(format!("{:<8}", ellipsis(&plain(&s.id), 8))),
                Span::styled(plain(&s.state), style),
            ]));
        }
        let held: Vec<&crate::model::SliceOwner> = p
            .slices
            .iter()
            .filter(|s| s.owner == "ui-designer" || !s.picked.is_empty())
            .collect();
        if !held.is_empty() || p.helper.is_some() {
            main.extend([Line::default(), title("Designer")]);
        }
        for s in held {
            let mut parts = Vec::new();
            if s.owner == "ui-designer" {
                parts.push(plain(&s.owner));
            }
            if !s.picked.is_empty() {
                parts.push(format!(
                    "picked {} commit{}",
                    s.picked.len(),
                    if s.picked.len() == 1 { "" } else { "s" }
                ));
            }
            main.push(Line::from(vec![
                Span::styled(
                    format!("  {:<11}", format!("slice {}", s.slice)),
                    theme::label(),
                ),
                Span::raw(parts.join(" · ")),
            ]));
        }
        if let Some(h) = &p.helper {
            main.push(Line::from(vec![
                Span::styled(format!("  {:<11}", "helper"), theme::label()),
                Span::raw(format!(
                    "slice {} {} · attempt {}",
                    h.slice,
                    plain(&h.state).replace('_', " "),
                    h.attempt
                )),
            ]));
        }
        let b = &p.budget;
        main.extend([Line::default(), title("Budget")]);
        main.push(budget_row(
            "iterations",
            b.iterations as f64,
            b.limits.max_iterations as f64,
            format!("{} of {}", b.iterations, b.limits.max_iterations),
        ));
        match b.tokens {
            Some(t) => main.push(budget_row(
                "tokens",
                t as f64,
                b.limits.max_tokens as f64,
                format!("{} of {}", thousands(t), thousands(b.limits.max_tokens)),
            )),
            None => main.push(muted("  tokens     not counted".into())),
        }
        main.push(budget_row(
            "minutes",
            b.minutes,
            b.limits.max_minutes,
            format!("{} of {}", number(b.minutes), number(b.limits.max_minutes)),
        ));
        if let Some(cp) = &p.last_checkpoint {
            main.push(Line::default());
            main.push(Line::from(vec![
                Span::styled(format!("{:<11}", "checkpoint"), theme::label()),
                Span::raw(format!(
                    "{} after {}",
                    plain(&cp.sha).chars().take(7).collect::<String>(),
                    match cp.follows.as_str() {
                        "red" | "green" => format!("a {} scenario", cp.follows),
                        other => plain(other),
                    }
                )),
            ]));
        }
    }
    main.extend([Line::default(), title("Latest activity")]);
    main.push(Line::from(Span::styled(
        "  from the activity log; f follows the live run",
        theme::dim(),
    )));
    let events: Vec<_> = d.events.iter().rev().take(5).collect();
    for e in events.into_iter().rev() {
        main.push(Line::from(Span::styled(
            format!(
                "  {}",
                ellipsis(&plain(&crate::ui::describe(e)), width.saturating_sub(2))
            ),
            theme::label(),
        )));
    }
    let table = criteria_table(&criteria_summary(d), width);
    if !table.is_empty() {
        main.push(Line::default());
        main.extend(table);
    }
    Page {
        main,
        groups: vec![card_group(task, detail, ref_width, now)],
    }
}

/// The keys that apply, each with what it does: only the stopped page lists them, because only there does each need its explanation.
fn can_do(can: &[(String, String)]) -> Vec<Line<'static>> {
    if can.is_empty() {
        return Vec::new();
    }
    let mut out = vec![Line::default(), title("What you can do")];
    out.extend(can.iter().map(|(k, l)| {
        Line::from(vec![
            Span::raw("  "),
            Span::styled(format!("{k:<8}"), theme::heading()),
            Span::styled(l.clone(), theme::label()),
        ])
    }));
    out
}

/// A card that stopped: why (the reason, how sure the machine is, what it summed up), what can be done, and the failing output's tail.
/// The questions an open gate carries, each with the machine's recommended answer; nothing when it has none.
fn question_lines(approval: &Approval, width: usize) -> Vec<Line<'static>> {
    let questions = questions_of(approval);
    if questions.is_empty() {
        return Vec::new();
    }
    let mut out = vec![Line::default(), title("Questions (a to answer)")];
    for (question, recommended) in questions {
        out.extend(hanging(
            vec![Span::raw("  "), Span::styled("? ", theme::label())],
            &question,
            width,
        ));
        if !recommended.is_empty() {
            out.push(Line::from(Span::styled(
                format!(
                    "    recommended: {}",
                    ellipsis(&plain(&recommended), width.saturating_sub(18))
                ),
                theme::dim(),
            )));
        }
    }
    out
}

/// `prefix` and `text` wrapped under itself, the text in `style`.
fn styled_hanging(
    prefix: Vec<Span<'static>>,
    text: &str,
    style: ratatui::style::Style,
    width: usize,
) -> Vec<Line<'static>> {
    hanging(prefix, text, width)
        .into_iter()
        .map(|line| {
            let mut spans = line.spans;
            if let Some(last) = spans.pop() {
                spans.push(Span::styled(last.content.into_owned(), style));
            }
            Line::from(spans)
        })
        .collect()
}

/// What a person decides a stop on, in the order they read it: whose problem it is, why, the failing line, what was tried,
/// what the machine suggests (and that it will do it), the other options and when it acts by itself. Only what is present.
/// `said` is the sentence the page already shows under its heading, not repeated.
fn stop_lines(
    view: &crate::gate::GateView,
    said: Option<&str>,
    width: usize,
    now: u64,
) -> Vec<Line<'static>> {
    use crate::gate;
    let key = |k: &str| vec![Span::raw("  "), Span::styled(format!("{k} "), theme::label())];
    let bullet = || vec![Span::raw("    "), Span::styled("· ", theme::label())];
    let mut out = Vec::new();
    if let Some(fault) = &view.fault {
        out.extend(hanging(key("Whose problem:"), &gate::fault_words(fault), width));
    }
    if let Some(reason) = view.reason.as_deref().filter(|r| Some(*r) != said) {
        out.extend(hanging(key("Why:"), reason, width));
    }
    if let Some(failing) = &view.failing {
        out.extend(styled_hanging(
            key("Failing:"),
            failing,
            theme::code(),
            width,
        ));
    }
    if !view.tried.is_empty() {
        out.push(Line::from(Span::styled("  Tried:", theme::label())));
        for tried in &view.tried {
            out.extend(hanging(bullet(), tried, width));
        }
    }
    if let Some(suggestion) = view.suggestion() {
        let by_itself = view.auto.as_ref().is_some_and(|a| !a.held && !a.retry);
        let label = if by_itself {
            "Luna will do:"
        } else {
            "Suggested (a does this):"
        };
        out.extend(styled_hanging(key(label), suggestion, theme::done(), width));
    }
    if view.options.len() > 1 {
        out.push(Line::from(Span::styled("  Other options:", theme::label())));
        for option in &view.options[1..] {
            out.extend(hanging(bullet(), option, width));
        }
    }
    if let Some(line) = gate::auto_line(view, now) {
        let held = view.auto.as_ref().is_none_or(|a| a.held);
        let style = if held {
            theme::label()
        } else {
            theme::working()
        };
        out.extend(styled_hanging(vec![Span::raw("  ")], &line, style, width));
    }
    if let Some(line) = gate::attempt_line(view) {
        out.extend(styled_hanging(
            vec![Span::raw("  ")],
            &line,
            theme::label(),
            width,
        ));
    }
    out
}

pub(crate) fn stopped_page(
    task: &Task,
    detail: Option<&TaskDetail>,
    can: &[(String, String)],
    width: usize,
    ref_width: usize,
    now: u64,
) -> Page {
    const SHOWN: usize = 20;
    let gate = detail.and_then(|d| {
        d.approvals
            .iter()
            .rev()
            .find(|a| a.kind_or_guess() == "escalated" && a.decision.is_none())
    });
    let decision = gate.map(|g| &g.requested["escalationDecision"]);
    // The label is the heading and the machine's own sentence (`task.reason`) sits under it; the enum word never shows. With no
    // decided reason the sentence is the heading's tail.
    let label = decision
        .and_then(|d| d["reason"].as_str())
        .map(escalation_words);
    let sentence = task
        .reason
        .as_deref()
        .map(plain)
        .filter(|r| !r.trim().is_empty());
    let (head, under) = match (label, sentence) {
        (Some(label), sentence) => (format!("✗ {} · {label}", task.status_label()), sentence),
        (None, Some(sentence)) => (format!("✗ {} · {sentence}", task.status_label()), None),
        (None, None) => (format!("✗ {}", task.status_label()), None),
    };
    let mut main = vec![Line::from(Span::styled(
        head,
        theme::lost().add_modifier(ratatui::style::Modifier::BOLD),
    ))];
    if let Some(sentence) = under {
        main.extend(hanging(vec![Span::raw("  ")], &sentence, width));
    }
    if let Some(g) = gate {
        let view = crate::gate::GateView::from_requested(&g.requested);
        let said = task.reason.as_deref().map(|r| crate::model::plain(r, 2_000));
        main.extend(stop_lines(&view, said.as_deref(), width, now));
    }
    if let Some(d) = decision {
        let mut how = Vec::new();
        if let Some(conf) = d["confidence"].as_f64() {
            how.push(format!("{:.0}% sure", conf * 100.0));
        }
        if let Some(source) = d["source"].as_str() {
            how.push(match source {
                "fact" => "settled by a fact".to_string(),
                "decision" => "judged by the escalation check".to_string(),
                "agent" => "from the agent's own word".to_string(),
                other => format!("by {}", plain(other)),
            });
        }
        if !how.is_empty() {
            main.push(Line::from(Span::styled(
                format!("  {}", how.join(" · ")),
                theme::label(),
            )));
        }
        if let Some(agent) = d["agentReason"].as_str() {
            main.push(Line::from(Span::styled(
                format!("  the agent said: {}", escalation_words(agent)),
                theme::label(),
            )));
        }
    }
    if let Some(to) = detail
        .and_then(|d| {
            d.events
                .iter()
                .rev()
                .find(|e| e.kind == "escalation.corrected")
        })
        .and_then(|e| e.payload["to"].as_str())
    {
        main.push(Line::from(Span::styled(
            format!("  corrected to: {}", escalation_words(to)),
            theme::done(),
        )));
    }
    if let Some(summary) = gate
        .and_then(|g| g.requested["summary"].as_str())
        .filter(|s| !s.trim().is_empty())
    {
        main.push(Line::default());
        main.extend(text::markdown(summary, width, 2));
    }
    if let Some(g) = gate {
        main.extend(gate_blocks(g, width));
        main.extend(question_lines(g, width));
    }
    main.extend(can_do(can));
    let tail = gate
        .and_then(|g| g.requested["outputTail"].as_str().map(str::to_string))
        .or_else(|| {
            detail.and_then(|d| {
                d.stage_runs
                    .iter()
                    .rev()
                    .find(|r| r.status == "failed")
                    .and_then(|r| run_error(d, r))
            })
        })
        .filter(|t| !t.trim().is_empty());
    let mut groups = Vec::new();
    if let Some(tail) = tail {
        let rows: Vec<String> = plain(&crate::gate::tidy(&tail))
            .lines()
            .map(|l| ellipsis(l, width.saturating_sub(4)))
            .collect();
        let hidden = rows.len().saturating_sub(SHOWN);
        main.extend([Line::default(), title("Output")]);
        if hidden > 0 {
            main.push(Line::from(Span::styled(
                format!("  ▸ {hidden} more lines (Earlier output, in the reference)"),
                theme::dim(),
            )));
            groups.push(RefGroup::new(
                "earlier",
                "Earlier output",
                format!("{hidden} lines"),
                rows[..hidden]
                    .iter()
                    .map(|l| Line::from(Span::styled(l.clone(), theme::code())))
                    .collect(),
            ));
        }
        main.extend(
            rows[hidden..]
                .iter()
                .map(|l| Line::from(Span::styled(format!("  {l}"), theme::code()))),
        );
    }
    if let Some(path) = gate.and_then(|g| g.requested["keptSandbox"]["path"].as_str()) {
        let until = gate
            .and_then(|g| g.requested["keptSandbox"]["until"].as_str())
            .map(|u| format!(" until {}", plain(u)))
            .unwrap_or_default();
        groups.push(RefGroup::new(
            "sandbox",
            "Sandbox",
            "kept",
            vec![Line::from(format!(
                "sandbox kept at {}{until}",
                plain(path)
            ))],
        ));
    }
    groups.push(card_group(
        task,
        detail,
        ref_width,
        crate::model::now_secs(),
    ));
    Page { main, groups }
}

/// The evidence pack to read the diff summary from. The machine trims `requested.evidence` at both ship gates (no `diffSummary`, no
/// scenarios), so the whole pack comes first: `task.evidence`, then the preview gate's `requested.pack`, then `requested.evidence`.
fn evidence_pack(d: &TaskDetail) -> Option<&Value> {
    let gate = d.latest_approval("awaiting_ship");
    [
        d.task.evidence.as_ref(),
        gate.map(|a| &a.requested["pack"]),
        gate.map(|a| &a.requested["evidence"]),
    ]
    .into_iter()
    .flatten()
    .find(|pack| pack["diffSummary"].is_object())
}

/// How a Jira ticket came to be read by the reviewer: the PR named it, a linked card carries it, or the `pr_link` decision picked it.
fn how_ticket(how: &str) -> &'static str {
    match how {
        "key" => "named by the PR",
        "fact" => "linked through a card",
        _ => "chosen by the pr_link decision",
    }
}

/// How a board card came to be linked: by a recorded fact (its Jira ticket is named by the PR, its branch or its PR is this one), or by the decision.
fn how_card(card: &Value) -> &'static str {
    match (card["how"].as_str(), card["fact"].as_str()) {
        (Some("fact"), Some("jira")) => "its ticket is named by the PR",
        (Some("fact"), Some("branch")) => "same branch",
        (Some("fact"), Some("pr")) => "same PR",
        (Some("fact"), _) => "matched by a recorded fact",
        _ => "chosen by the pr_link decision",
    }
}

/// A card's id as the board shows it: the first eight characters.
fn short_card(id: &str) -> String {
    plain(&id.chars().take(8).collect::<String>())
}

/// "Reviewed against": the Jira tickets and board cards the reviewer checked the change against, each with how it was linked, and a
/// suggestion ("possibly DISC-123 · summary?") when the `pr_link` decision stayed under its bar. A detail from before links lists its `tickets`.
fn reviewed_against(r: &Value, width: usize) -> Vec<Line<'static>> {
    let links = &r["links"];
    let (jira, cards, suggestion): (Vec<&Value>, Vec<&Value>, Option<&Value>) = if links.is_object()
    {
        let list = |k: &str| -> Vec<&Value> {
            links[k]
                .as_array()
                .map(|a| {
                    a.iter()
                        .filter(|v| v["key"].is_string() || v["id"].is_string())
                        .collect()
                })
                .unwrap_or_default()
        };
        (
            list("jira"),
            list("cards"),
            Some(&links["suggestion"]).filter(|s| s["id"].is_string()),
        )
    } else {
        let tickets = r["tickets"]
            .as_array()
            .map(|t| t.iter().filter(|t| t["key"].is_string()).collect())
            .unwrap_or_default();
        (tickets, Vec::new(), None)
    };
    if jira.is_empty() && cards.is_empty() && suggestion.is_none() {
        return Vec::new();
    }
    let mut out = vec![
        Line::default(),
        Line::from(Span::styled("  Reviewed against", theme::label())),
    ];
    for t in jira {
        let summary = t["summary"].as_str().unwrap_or("");
        let text = match t["how"].as_str() {
            Some(how) => format!("{summary}  · {}", how_ticket(how)),
            None => summary.to_string(),
        };
        out.extend(hanging(
            vec![Span::styled(
                format!("    {}  ", plain(t["key"].as_str().unwrap_or("?"))),
                theme::code(),
            )],
            &text,
            width,
        ));
    }
    for c in cards {
        out.extend(hanging(
            vec![Span::styled(
                format!("    card {}  ", short_card(c["id"].as_str().unwrap_or("?"))),
                theme::code(),
            )],
            &format!("{}  · {}", c["title"].as_str().unwrap_or(""), how_card(c)),
            width,
        ));
    }
    if let Some(s) = suggestion {
        let id = s["id"].as_str().unwrap_or("?");
        let who = if s["kind"].as_str() == Some("card") {
            format!("card {}", short_card(id))
        } else {
            plain(id)
        };
        out.push(muted(format!(
            "    possibly {who} · {}?",
            plain(s["title"].as_str().unwrap_or(""))
        )));
    }
    out
}

/// The acceptance criteria of the linked tickets and cards, each ticked, failed, unclear or unchecked. Nothing for a review with none.
fn review_criteria(r: &Value, width: usize) -> Vec<Line<'static>> {
    let rows: Vec<&Value> = r["criteria"]
        .as_array()
        .map(|a| a.iter().filter(|c| c["criterion"].is_string()).collect())
        .unwrap_or_default();
    if rows.is_empty() {
        return Vec::new();
    }
    let met = rows.iter().filter(|c| c["verdict"].as_str() == Some("met")).count();
    let mut out = vec![
        Line::default(),
        Line::from(Span::styled(
            format!("  Acceptance criteria ({met} of {} met)", rows.len()),
            theme::label(),
        )),
    ];
    for c in rows {
        let (glyph, style) = match c["verdict"].as_str() {
            Some("met") => ("✓", theme::done()),
            Some("unmet") => ("✗", theme::lost()),
            Some("unsure") => ("?", theme::flag()),
            _ => ("·", theme::dim()),
        };
        out.extend(hanging(
            vec![Span::styled(
                format!("    {glyph} {}  ", plain(c["source"].as_str().unwrap_or("?"))),
                style,
            )],
            c["criterion"].as_str().unwrap_or(""),
            width,
        ));
    }
    out
}

/// What a big PR's review did not read (a cap on its shards) and the generated or lock files it left out before reading, so the
/// person sees both before posting. Nothing for a review that read everything.
fn review_coverage(r: &Value, width: usize) -> Vec<Line<'static>> {
    let mut out = Vec::new();
    let unread: Vec<&Value> = r["unreviewed"]
        .as_array()
        .map(|a| a.iter().filter(|u| u["path"].is_string()).collect())
        .unwrap_or_default();
    if !unread.is_empty() {
        let lines: i64 = unread.iter().filter_map(|u| u["lines"].as_i64()).sum();
        let names: Vec<String> = unread
            .iter()
            .take(12)
            .filter_map(|u| u["path"].as_str().map(plain))
            .collect();
        let more = unread.len().saturating_sub(12);
        let list = if more > 0 {
            format!("{}, and {more} more", names.join(", "))
        } else {
            names.join(", ")
        };
        out.push(Line::default());
        out.extend(hanging(
            vec![Span::styled(
                format!("  Not reviewed: {} files, {lines} lines  ", unread.len()),
                theme::flag(),
            )],
            &list,
            width,
        ));
    }
    let skipped = r["skipped"].as_array().map(|a| a.len()).unwrap_or(0);
    if skipped > 0 {
        if unread.is_empty() {
            out.push(Line::default());
        }
        out.push(muted(format!("  Skipped: {skipped} generated/lock files")));
    }
    out
}

/// A card at or past shipping: the release question first when there is one, then what changed and why, what review found by
/// level, the PR, the evidence and the ship checklist.
/// A review of someone else's PR, waiting for "post the verdict?": what goes to GitHub if you say yes. The verdict, the
/// body, every line comment where it lands, and what the review found, so the decision is made on what is posted.
fn review_to_post(a: &Approval, width: usize) -> Vec<Line<'static>> {
    let r = &a.requested;
    let answer = &r["answer"];
    let verdict = r["verdict"]
        .as_str()
        .or(answer["verdict"].as_str())
        .unwrap_or("comment");
    let (glyph, word, style) = match verdict {
        "approve" => ("✓", "Approve", theme::done()),
        "request_changes" => ("✗", "Request changes", theme::lost()),
        _ => ("•", "Comment", theme::label()),
    };
    let posted = r["posted"].as_bool().unwrap_or(false);
    let mut out = vec![
        title("Review to post"),
        Line::from(vec![
            Span::styled(format!("  {glyph} {word}"), style),
            Span::styled(
                if posted {
                    "  · posted".to_string()
                } else {
                    "  · not posted yet".to_string()
                },
                theme::dim(),
            ),
        ]),
    ];
    out.extend(review_coverage(r, width));
    out.extend(reviewed_against(r, width));
    out.extend(review_criteria(r, width));
    // The body is the one the machine will send: the review action's own payload when it is there, else the summary.
    let post = r["actions"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|act| act["kind"].as_str() == Some("pr_review_post"));
    let body = post
        .and_then(|act| act["payload"]["body"].as_str())
        .or(r["summary"].as_str())
        .or(answer["summary"].as_str())
        .unwrap_or("");
    if !body.trim().is_empty() {
        out.push(Line::default());
        out.push(Line::from(Span::styled("  Body", theme::label())));
        out.extend(text::markdown(body, width, 4));
    }
    let comments: Vec<&Value> = answer["comments"]
        .as_array()
        .map(|c| c.iter().collect())
        .unwrap_or_default();
    out.push(Line::default());
    if comments.is_empty() {
        out.push(muted("  No line comments.".to_string()));
    } else {
        out.push(Line::from(Span::styled(
            format!("  Line comments ({})", comments.len()),
            theme::label(),
        )));
        for c in comments {
            let at = format!(
                "    {}:{}  ",
                plain(c["path"].as_str().unwrap_or("?")),
                c["line"].as_i64().unwrap_or(0)
            );
            out.extend(hanging(
                vec![Span::styled(at, theme::code())],
                c["body"].as_str().unwrap_or(""),
                width,
            ));
        }
    }
    // A re-review also answers our own threads: each reply, whether it resolves the thread, and who settled it.
    let replies: Vec<&Value> = post
        .and_then(|act| act["payload"]["threadReplies"].as_array())
        .map(|t| t.iter().collect())
        .unwrap_or_default();
    if !replies.is_empty() {
        out.push(Line::default());
        out.push(Line::from(Span::styled(
            format!("  Thread replies ({})", replies.len()),
            theme::label(),
        )));
        for t in replies {
            let resolves = t["resolve"].as_bool().unwrap_or(false);
            let (word, style) = if resolves {
                ("resolve", theme::done())
            } else {
                ("open", theme::flag())
            };
            let mut spans = vec![Span::styled(format!("    {word}  "), style)];
            if let Some(level) = t["severity"].as_str() {
                spans.push(Span::styled(
                    format!("{}  ", level.replace('_', " ")),
                    theme::flag(),
                ));
            }
            let line = t["line"]
                .as_i64()
                .map(|l| format!(":{l}"))
                .unwrap_or_default();
            spans.push(Span::styled(
                format!("{}{line}  ", plain(t["path"].as_str().unwrap_or("the PR"))),
                theme::code(),
            ));
            if t["by"].as_str() == Some("decision") {
                let why = t["settled"].as_str().unwrap_or("settled").replace('_', " ");
                spans.push(Span::styled(format!("(Jev: {why})  "), theme::dim()));
            }
            out.extend(hanging(spans, t["body"].as_str().unwrap_or(""), width));
        }
    }
    let findings: Vec<&Value> = r["findings"]
        .as_array()
        .or(answer["findings"].as_array())
        .map(|f| f.iter().collect())
        .unwrap_or_default();
    if !findings.is_empty() {
        out.push(Line::default());
        out.push(Line::from(Span::styled(
            format!("  Findings ({})", findings.len()),
            theme::label(),
        )));
        for f in findings {
            let level = f["severity"].as_str().unwrap_or("note").replace('_', " ");
            let lead = format!(
                "    {level}  {}:{}  ",
                plain(f["path"].as_str().unwrap_or("?")),
                f["line"].as_i64().unwrap_or(0)
            );
            let mut prefix = vec![Span::styled(lead, theme::flag())];
            // Shown at the gate only: the confirmation doubted this finding, and the posted comment carries no mark.
            if f["unsure"].as_bool().unwrap_or(false) {
                prefix.push(Span::styled("unsure  ", theme::dim()));
            }
            out.extend(hanging(prefix, f["title"].as_str().unwrap_or(""), width));
        }
    }
    // What the filters did before the gate: findings dropped as already raised, and severities moved.
    let raised: Vec<&Value> = r["alreadyRaised"]
        .as_array()
        .map(|a| a.iter().collect())
        .unwrap_or_default();
    if !raised.is_empty() {
        out.push(Line::default());
        out.push(Line::from(Span::styled(
            format!("  Already raised ({})", raised.len()),
            theme::label(),
        )));
        for d in raised {
            let lead = format!(
                "    {}:{}  by {}  ",
                plain(d["path"].as_str().unwrap_or("?")),
                d["line"].as_i64().unwrap_or(0),
                plain(d["by"].as_str().unwrap_or("someone"))
            );
            out.extend(hanging(
                vec![Span::styled(lead, theme::dim())],
                d["title"].as_str().unwrap_or(""),
                width,
            ));
        }
    }
    let moved: Vec<&Value> = r["recalibrated"]
        .as_array()
        .map(|a| a.iter().collect())
        .unwrap_or_default();
    if !moved.is_empty() {
        out.push(Line::default());
        out.push(Line::from(Span::styled(
            format!("  Severity changed ({})", moved.len()),
            theme::label(),
        )));
        for m in moved {
            let title = r["findings"]
                .as_array()
                .into_iter()
                .flatten()
                .find(|f| f["id"].as_str().is_some() && f["id"] == m["id"])
                .and_then(|f| f["title"].as_str())
                .unwrap_or("");
            let lead = format!(
                "    {} → {}  ",
                m["from"].as_str().unwrap_or("?").replace('_', " "),
                m["to"].as_str().unwrap_or("?").replace('_', " ")
            );
            out.extend(hanging(vec![Span::styled(lead, theme::flag())], title, width));
        }
    }
    out
}

pub(crate) fn result_page(
    task: &Task,
    detail: Option<&TaskDetail>,
    prs: &[PullRequest],
    width: usize,
    ref_width: usize,
    now: u64,
) -> Page {
    let Some(d) = detail else {
        return Page::of(vec![
            title("Result"),
            Line::default(),
            muted("  loading…".into()),
        ]);
    };
    let mut main = Vec::new();
    let open = d.open_approval();
    if let Some(a) = open.filter(|a| a.is_ship_approval()) {
        let question = plain(
            a.requested["question"]
                .as_str()
                .unwrap_or("safe to release now?"),
        );
        if a.requested["risk"].as_str() == Some("high") || ship_risk_is_high(detail) {
            main.push(Line::from(Span::styled(
                format!("⚑ release owner: {question}"),
                theme::flag(),
            )));
        } else {
            main.push(title(&format!("Release question: {question}")));
        }
        for item in a.requested["checklist"].as_array().into_iter().flatten() {
            let ok = item["ok"].as_bool().unwrap_or(false);
            main.push(Line::from(vec![
                Span::styled(
                    format!("  {} ", if ok { "✓" } else { "✗" }),
                    if ok { theme::done() } else { theme::lost() },
                ),
                Span::raw(plain(
                    item["detail"]
                        .as_str()
                        .unwrap_or(item["id"].as_str().unwrap_or("")),
                )),
            ]));
        }
        main.push(Line::default());
    } else if let Some(a) =
        open.filter(|a| task.route == "review" && a.kind_or_guess() == "awaiting_ship")
    {
        main.extend(review_to_post(a, width));
        main.push(Line::default());
    } else if let Some(a) = open.filter(|a| a.kind_or_guess() == "reviewing_memory") {
        let blocks = gate_blocks(a, width);
        if !blocks.is_empty() {
            main.extend(blocks);
            main.push(Line::default());
        }
    }
    let pack = evidence_pack(d);
    if let Some(summary) = pack.map(|p| &p["diffSummary"]).filter(|s| s.is_object()) {
        main.push(title("Summary"));
        if let Some(what) = summary["what"].as_str() {
            main.extend(text::markdown(what, width, 2));
        }
        if let Some(why) = summary["why"].as_str() {
            main.extend(hanging(
                vec![Span::styled("  Why  ", theme::label())],
                why,
                width,
            ));
        }
        main.push(Line::default());
    }
    let open_findings: Vec<_> = d
        .reports
        .as_ref()
        .and_then(|r| r.verify.as_ref())
        .map(|v| {
            v.findings
                .iter()
                .filter(|f| f.resolution.is_none())
                .collect()
        })
        .unwrap_or_default();
    if !open_findings.is_empty() {
        let levels = [
            ("blocker", "blocker"),
            ("should_fix", "should fix"),
            ("nit", "nit"),
        ];
        let counts: Vec<String> = levels
            .iter()
            .filter_map(|(id, name)| {
                Some(open_findings.iter().filter(|f| f.level() == *id).count())
                    .filter(|n| *n > 0)
                    .map(|n| format!("{n} {name}"))
            })
            .collect();
        main.extend([
            title("Findings"),
            Line::from(Span::styled(
                format!("  {}", counts.join(" · ")),
                theme::label(),
            )),
        ]);
        for (id, name) in levels {
            for f in open_findings.iter().filter(|f| f.level() == id) {
                // The level in a fixed column, the words wrapped under themselves, the place dim on a line of its own.
                let label = Span::styled(
                    format!("{name:<13}"),
                    if id == "blocker" {
                        theme::lost()
                    } else {
                        theme::label()
                    },
                );
                main.extend(hanging(
                    vec![Span::raw("  "), label],
                    &plain(&f.title),
                    width,
                ));
                if !f.path.is_empty() {
                    main.push(Line::from(Span::styled(
                        format!(
                            "               {}:{}",
                            truncate_middle(&plain(&f.path), 50),
                            f.line
                        ),
                        theme::dim(),
                    )));
                }
            }
        }
        main.push(Line::default());
    }
    let pr = match (
        pr_for(task, prs),
        d.ship.as_ref().filter(|s| s.pr.number > 0),
    ) {
        (Some(pr), _) => Some(format!(
            "{} · checks {} · {}",
            pr.key(),
            pr.checks_label(),
            pr.review_label()
        )),
        (None, Some(ship)) => Some(format!(
            "#{} · {}",
            ship.pr.number,
            if ship.ready {
                "every item passes"
            } else {
                "waiting on the items below"
            }
        )),
        _ => pr_url(d),
    };
    if let Some(pr) = pr {
        main.push(Line::from(vec![
            Span::styled(format!("{:<11}", "PR"), theme::label()),
            Span::raw(plain(&pr)),
        ]));
    }
    if !d.artifacts.is_empty() {
        let mut line = vec![
            Span::styled(format!("{:<11}", "Evidence"), theme::label()),
            Span::raw(format!(
                "{} file{}",
                d.artifacts.len(),
                if d.artifacts.len() == 1 { "" } else { "s" }
            )),
        ];
        if crate::open::opener().is_some() {
            line.push(Span::styled(" · o opens the folder", theme::label()));
        }
        main.push(Line::from(line));
    }
    if let Some(ship) = d.ship.as_ref().filter(|s| !s.checklist.is_empty()) {
        main.extend([Line::default(), title("Ship checklist")]);
        for item in &ship.checklist {
            main.push(Line::from(vec![
                Span::styled(
                    format!("  {} ", if item.ok { "✓" } else { "✗" }),
                    if item.ok {
                        theme::done()
                    } else {
                        theme::lost()
                    },
                ),
                Span::raw(format!("{:<10}", plain(&item.id).replace('_', " "))),
                Span::styled(plain(&item.detail), theme::label()),
            ]));
        }
    }
    // The stops Luna answered without anyone: the person at the release question should know how many, and what each was.
    let answered = crate::gate::answered_stops(d);
    if !answered.is_empty() {
        main.extend([
            Line::default(),
            title(&format!("Stops Luna answered by itself ({})", answered.len())),
        ]);
        for line in &answered {
            main.extend(hanging(
                vec![Span::raw("  "), Span::styled("· ", theme::label())],
                line,
                width,
            ));
        }
    }
    let mut groups = Vec::new();
    if let Some(pack) = pack {
        let lines: Vec<Line<'static>> = crate::ui::pack_lines(pack)
            .iter()
            .map(|l| Line::from(ellipsis(l, ref_width)))
            .collect();
        if !lines.is_empty() {
            groups.push(RefGroup::new(
                "pack",
                "Evidence pack",
                format!("{} lines", lines.len()),
                lines,
            ));
        }
    }
    groups.push(card_group(task, detail, ref_width, now));
    Page { main, groups }
}

/// A gate that asks a question: the question and its choices first (the triage questions numbered, each with the machine's
/// suggested answer; the intake candidates; the proposed setup), then where the card came from as reference.
pub(crate) fn gate_page(
    task: &Task,
    detail: Option<&TaskDetail>,
    width: usize,
    ref_width: usize,
    now: u64,
) -> Page {
    let mut main = vec![title(
        &gate_question(task, detail).unwrap_or_else(|| task.status_label()),
    )];
    if let Some(approval) = detail.and_then(TaskDetail::open_approval) {
        let settled = settled_by_council_of(approval);
        if !settled.is_empty() {
            main.push(Line::default());
            main.push(title("Settled by the council (T to overrule)"));
            for (question, answer, confidence, evidence) in settled {
                main.extend(hanging(
                    vec![Span::raw("  "), Span::styled("- ", theme::label())],
                    &format!("{question} {answer} ({confidence:.2})"),
                    width,
                ));
                if !evidence.is_empty() {
                    main.push(Line::from(Span::styled(
                        format!("    evidence: {}", plain(&evidence.join(", "))),
                        theme::dim(),
                    )));
                }
            }
        }
        for (i, (question, suggested)) in questions_of(approval).into_iter().enumerate() {
            main.push(Line::default());
            main.extend(hanging(
                vec![
                    Span::raw("  "),
                    Span::styled(format!("{}. ", i + 1), theme::label()),
                ],
                &question,
                width,
            ));
            if !suggested.is_empty() {
                main.push(Line::from(Span::styled(
                    format!("     suggested: {}", plain(&suggested)),
                    theme::dim(),
                )));
            }
        }
        main.extend(gate_blocks(approval, width));
    }
    let intake = intake_gate_lines(detail);
    if !intake.is_empty() {
        main.push(Line::default());
        main.extend(intake);
    }
    let mut groups = Vec::new();
    let origin = origin_lines(task, detail);
    if !origin.is_empty() {
        let n = origin.len();
        groups.push(RefGroup::new(
            "origin",
            "Origin",
            format!("{n} lines"),
            origin,
        ));
    }
    groups.push(card_group(task, detail, ref_width, now));
    Page { main, groups }
}

#[cfg(test)]
mod tests {
    use crate::{
        detail::Section,
        testkit::{plan_gate_app, render},
    };

    fn open_review() -> crate::app::App {
        let mut app = plan_gate_app();
        app.detail_section = Section::Review;
        app
    }

    /// The main pane of a 180-column render: the screen's rows cut to the text between the rail and the side pane.
    fn main_pane(screen: &str) -> String {
        screen
            .lines()
            .map(|r| {
                r.chars()
                    .skip(17)
                    .take(94)
                    .collect::<String>()
                    .trim_end()
                    .to_string()
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// The rail's rows of a 180-column render of a card: the popup's left column, below its bar.
    fn rail_of(screen: &str) -> String {
        screen
            .lines()
            .skip(8)
            .take(14)
            .map(|r| r.chars().skip(9).take(14).collect::<String>())
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// A review of someone else's PR waiting to post its verdict, as the machine stores the gate.
    fn review_verdict_app(verdict: &str) -> crate::app::App {
        use serde_json::json;
        let task = crate::testkit::task_json(
            "59a9958500aa",
            "PR #2292: fix(cycles): stale a removed participant's rater feedback",
            "awaiting_ship",
            "Ship",
            json!({"route": "review", "waitingOnYou": true}),
        );
        let summary = "Stales a removed participant's submissions before task cleanup, in all three removal paths.";
        let requested = json!({
            "verdict": verdict, "summary": summary, "posted": false, "reason": "verdict",
            "answer": {"kind": "done", "verdict": verdict, "summary": summary,
                "comments": [{"path": "src/cycles/remove.ts", "line": 42, "side": "RIGHT", "body": "This drops the rater rows before the audit copy is taken."}],
                "findings": [{"path": "src/cycles/remove.ts", "line": 42, "severity": "should_fix", "title": "Audit copy taken too late", "body": "b", "confidence": 0.8}]},
            "findings": [{"path": "src/cycles/remove.ts", "line": 42, "severity": "should_fix", "title": "Audit copy taken too late", "body": "b", "confidence": 0.8}],
            "comments": 1,
            "actions": [{"kind": "pr_review_post", "target": "https://github.com/viapeople-inc/Discover/pull/2292", "payload": {"event": "REQUEST_CHANGES", "body": summary}}]
        });
        let mut app = crate::testkit::open_card(
            task,
            json!({"approvals": [{"id": "r1", "kind": "awaiting_ship", "decision": null, "createdAt": "2026-11-12T15:42:08Z", "requested": requested}]}),
        );
        app.detail_section = Section::Result;
        app
    }

    #[test]
    fn a_review_waiting_to_post_shows_the_verdict_the_body_the_line_comments_and_the_findings() {
        let mut app = review_verdict_app("request_changes");
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        for needle in [
            "Review to post",
            "Request changes",
            "Stales a removed participant's submissions",
            "src/cycles/remove.ts:42",
            "This drops the rater rows",
            "should fix",
            "Audit copy taken too late",
            "not posted yet",
        ] {
            assert!(main.contains(needle), "no {needle:?} in\n{main}");
        }
    }

    #[test]
    fn a_review_marks_unsure_findings_and_lists_what_it_dropped_or_recalibrated() {
        let mut app = review_verdict_app("request_changes");
        if let Some(d) = app.detail.as_mut() {
            let r = &mut d.approvals[0].requested;
            r["findings"][0]["unsure"] = serde_json::json!(true);
            r["findings"][0]["id"] = serde_json::json!("F1");
            r["alreadyRaised"] = serde_json::json!([
                {"id": "F9", "title": "Missing owner check", "path": "src/a.ts", "line": 4, "by": "coderabbit"}
            ]);
            r["recalibrated"] = serde_json::json!([{"id": "F1", "from": "should_fix", "to": "bug"}]);
        }
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        for needle in [
            "unsure",
            "Audit copy taken too late",
            "Already raised (1)",
            "Missing owner check",
            "coderabbit",
            "Severity changed (1)",
            "should fix",
            "bug",
        ] {
            assert!(main.contains(needle), "no {needle:?} in\n{main}");
        }
        let mut bare = review_verdict_app("comment");
        let screen = render(&mut bare, 180, 60);
        let main = main_pane(&screen);
        assert!(!main.contains("Already raised") && !main.contains("Severity changed") && !main.contains("unsure"));
    }

    #[test]
    fn a_re_review_lists_each_thread_reply_as_resolve_or_open_with_who_settled_it() {
        let mut app = review_verdict_app("comment");
        if let Some(d) = app.detail.as_mut() {
            d.approvals[0].requested["actions"][0]["payload"]["threadReplies"] = serde_json::json!([
                {"threadId": "T1", "body": "Fixed in `abc1234`.", "resolve": true, "by": "decision", "settled": "fixed", "path": "src/a.ts", "line": 3},
                {"threadId": "T2", "body": "Fair point, resolving.", "resolve": true, "by": "decision", "settled": "reply_holds", "path": "src/b.ts", "line": null},
                {"threadId": "T3", "body": "Still open because the loop still skips a row.", "resolve": false, "by": "reviewer", "severity": "bug", "path": "src/c.ts", "line": 9},
                {"threadId": "T4", "body": "Agreed, thanks.", "resolve": true, "by": "reviewer", "path": "src/d.ts", "line": 1}
            ]);
        }
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        for needle in [
            "Thread replies (4)",
            "resolve",
            "src/a.ts:3",
            "Fixed in `abc1234`.",
            "Jev: fixed",
            "Jev: reply holds",
            "Fair point, resolving.",
            "open",
            "bug",
            "src/c.ts:9",
            "Still open because the loop still skips a row.",
            "Agreed, thanks.",
        ] {
            assert!(main.contains(needle), "no {needle:?} in\n{main}");
        }
        // A review with no thread replies shows no such list.
        let mut bare = review_verdict_app("comment");
        let screen = render(&mut bare, 180, 60);
        assert!(!main_pane(&screen).contains("Thread replies"));
    }

    #[test]
    fn a_review_says_what_it_did_not_read_and_how_many_files_it_left_out() {
        let mut app = review_verdict_app("comment");
        if let Some(d) = app.detail.as_mut() {
            d.approvals[0].requested["unreviewed"] = serde_json::json!([
                {"path": "docs/guide.md", "lines": 504},
                {"path": "test/a.test.ts", "lines": 30}
            ]);
            d.approvals[0].requested["skipped"] = serde_json::json!([
                {"path": "pnpm-lock.yaml", "lines": 4200, "reason": "lockfile"},
                {"path": "dist/app.min.js", "lines": 12, "reason": "generated"}
            ]);
        }
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        for needle in ["Not reviewed: 2 files, 534 lines", "docs/guide.md", "test/a.test.ts", "Skipped: 2 generated/lock files"] {
            assert!(main.contains(needle), "no {needle:?} in\n{main}");
        }
        // A review that read everything says nothing of the kind.
        let mut bare = review_verdict_app("comment");
        let screen = render(&mut bare, 180, 60);
        let main = main_pane(&screen);
        assert!(!main.contains("Not reviewed") && !main.contains("Skipped:"));
    }

    #[test]
    fn a_review_shows_its_acceptance_criteria_checklist_and_none_when_nothing_was_linked() {
        let mut app = review_verdict_app("comment");
        if let Some(d) = app.detail.as_mut() {
            d.approvals[0].requested["criteria"] = serde_json::json!([
                {"source": "DISC-12", "criterion": "Rows are exported", "verdict": "met"},
                {"source": "DISC-12", "criterion": "Header is first", "verdict": "unmet"},
                {"source": "card abcdef12", "criterion": "Works offline", "verdict": "unsure"},
                {"source": "card abcdef12", "criterion": "Is fast", "verdict": "unchecked"}
            ]);
        }
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        for needle in [
            "Acceptance criteria (1 of 4 met)",
            "✓ DISC-12  Rows are exported",
            "✗ DISC-12  Header is first",
            "? card abcdef12  Works offline",
            "· card abcdef12  Is fast",
        ] {
            assert!(main.contains(needle), "no {needle:?} in\n{main}");
        }
        let mut bare = review_verdict_app("comment");
        let screen = render(&mut bare, 180, 60);
        assert!(!main_pane(&screen).contains("Acceptance criteria"));
    }

    #[test]
    fn a_review_waiting_to_post_says_which_jira_tickets_it_was_checked_against() {
        let mut app = review_verdict_app("comment");
        if let Some(d) = app.detail.as_mut() {
            d.approvals[0].requested["tickets"] = serde_json::json!([
                {"key": "DISC-939", "url": "https://a.atlassian.net/browse/DISC-939", "summary": "Stale removed raters' feedback"},
                {"key": "DISC-12", "url": "https://a.atlassian.net/browse/DISC-12", "summary": "Audit copy"}
            ]);
        }
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        for needle in [
            "Reviewed against",
            "DISC-939",
            "Stale removed raters' feedback",
            "DISC-12",
            "Audit copy",
        ] {
            assert!(main.contains(needle), "no {needle:?} in\n{main}");
        }
        // A review with no ticket linked has no such line.
        let mut bare = review_verdict_app("comment");
        let screen = render(&mut bare, 180, 60);
        assert!(!main_pane(&screen).contains("Reviewed against"));
    }

    #[test]
    fn a_review_lists_the_tickets_and_cards_it_was_linked_to_and_how() {
        let mut app = review_verdict_app("comment");
        if let Some(d) = app.detail.as_mut() {
            d.approvals[0].requested["links"] = serde_json::json!({
                "at": "2026-11-12T10:00:00.000Z",
                "jira": [
                    {"key": "DISC-939", "url": "https://a.atlassian.net/browse/DISC-939", "summary": "Stale removed raters' feedback", "how": "key"},
                    {"key": "DISC-12", "url": "https://a.atlassian.net/browse/DISC-12", "summary": "Audit copy", "how": "fact"},
                    {"key": "DISC-7", "url": "https://a.atlassian.net/browse/DISC-7", "summary": "Export rows", "how": "decision"}
                ],
                "cards": [
                    {"id": "7f3c9a1e-0000-4000-8000-000000000001", "title": "Remove a rater", "how": "fact", "fact": "branch"},
                    {"id": "b21e77c0-0000-4000-8000-000000000002", "title": "Audit trail", "how": "fact", "fact": "pr"},
                    {"id": "0d4c5b9f-0000-4000-8000-000000000003", "title": "Export", "how": "decision"}
                ]
            });
        }
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        for needle in [
            "Reviewed against",
            "DISC-939",
            "Stale removed raters' feedback",
            "named by the PR",
            "DISC-12",
            "Audit copy",
            "linked through a card",
            "DISC-7",
            "chosen by the pr_link decision",
            "card 7f3c9a1e",
            "Remove a rater",
            "same branch",
            "card b21e77c0",
            "Audit trail",
            "same PR",
            "card 0d4c5b9f",
            "Export",
        ] {
            assert!(main.contains(needle), "no {needle:?} in\n{main}");
        }
        assert!(!main.contains("possibly"), "{main}");
    }

    #[test]
    fn a_review_whose_decision_stayed_under_the_bar_shows_the_suggestion_and_links_nothing() {
        let mut app = review_verdict_app("comment");
        if let Some(d) = app.detail.as_mut() {
            d.approvals[0].requested["links"] = serde_json::json!({
                "at": "2026-11-12T10:00:00.000Z",
                "jira": [],
                "cards": [],
                "suggestion": {"kind": "jira", "id": "DISC-123", "title": "Export to CSV", "confidence": 0.55, "url": "https://a.atlassian.net/browse/DISC-123"}
            });
        }
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        assert!(
            main.contains("possibly DISC-123 · Export to CSV?"),
            "no suggestion in\n{main}"
        );
        assert!(main.contains("Reviewed against"), "{main}");
        assert!(!main.contains("named by the PR"), "{main}");
        // A card suggestion reads the same, by its short id.
        if let Some(d) = app.detail.as_mut() {
            d.approvals[0].requested["links"]["suggestion"] = serde_json::json!({"kind": "card", "id": "7f3c9a1e-0000-4000-8000-000000000001", "title": "Pay button", "confidence": 0.5});
        }
        let screen = render(&mut app, 180, 60);
        assert!(
            main_pane(&screen).contains("possibly card 7f3c9a1e · Pay button?"),
            "{}",
            main_pane(&screen)
        );
    }

    #[test]
    fn a_review_with_links_but_no_tickets_key_reads_them_from_links_and_an_old_one_from_tickets() {
        // The links win over the older `tickets` list of the same detail, so a ticket is not listed twice.
        let mut app = review_verdict_app("comment");
        if let Some(d) = app.detail.as_mut() {
            d.approvals[0].requested["tickets"] =
                serde_json::json!([{"key": "DISC-1", "url": "u", "summary": "Once"}]);
            d.approvals[0].requested["links"] = serde_json::json!({"at": "t", "jira": [{"key": "DISC-1", "url": "u", "summary": "Once", "how": "key"}], "cards": []});
        }
        let screen = render(&mut app, 180, 60);
        assert_eq!(
            main_pane(&screen).matches("DISC-1").count(),
            1,
            "{}",
            main_pane(&screen)
        );
    }

    #[test]
    fn an_approving_review_with_nothing_to_flag_says_so() {
        let mut app = review_verdict_app("approve");
        if let Some(d) = app.detail.as_mut() {
            let r = &mut d.approvals[0].requested;
            r["answer"]["comments"] = serde_json::json!([]);
            r["answer"]["findings"] = serde_json::json!([]);
            r["findings"] = serde_json::json!([]);
            r["comments"] = serde_json::json!(0);
        }
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        assert!(main.contains("Approve"), "{main}");
        assert!(main.contains("No line comments"), "{main}");
    }

    #[test]
    fn the_plan_gate_opens_on_review_with_flags_then_brief_criteria_steps_and_rollback_in_that_order()
     {
        let mut app = plan_gate_app();
        assert_eq!(app.detail_section, Section::Review);
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        let at = |needle: &str| {
            main.find(needle)
                .unwrap_or_else(|| panic!("no {needle:?} in\n{main}"))
        };
        assert!(
            at("⚑ ") < at("Brief")
                && at("Brief") < at("Criteria")
                && at("Criteria") < at("Steps")
                && at("Steps") < at("Rollback"),
            "{main}"
        );
        assert!(
            main.contains("⚑ plan: step 3 names a file outside the code map"),
            "the flag carries the plan check's reason\n{main}"
        );
        assert!(
            main.contains("▏ • the endpoint streams rows"),
            "the brief goes through the markdown renderer\n{main}"
        );
        for gone in [
            "Criteria to build",
            "Slices",
            "Outcome",
            "Checks",
            "Code map",
        ] {
            assert!(
                !main.contains(gone),
                "{gone} belongs to the reference, not the first page\n{main}"
            );
        }
    }

    #[test]
    fn at_180x50_the_first_page_holds_the_flags_the_brief_the_criteria_and_the_steps() {
        let mut app = plan_gate_app();
        let main = main_pane(&render(&mut app, 180, 50));
        for want in [
            "⚑ plan:",
            "Brief",
            "Criteria",
            "C5  a person without access",
            "Steps",
            "4  Add the export button",
        ] {
            assert!(main.contains(want), "{want} is on the first screen\n{main}");
        }
    }

    #[test]
    fn each_criterion_is_printed_once_with_its_scenarios_under_it() {
        let mut app = open_review();
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        for text in [
            "exports every column the report shows",
            "escapes commas, quotes and newlines",
            "a person without access gets a 403",
        ] {
            assert_eq!(
                main.matches(text).count(),
                1,
                "{text} appears once in the main pane\n{main}"
            );
        }
        let c1 = main
            .lines()
            .position(|l| l.contains("C1  exports every column"))
            .expect("C1 row");
        let rows: Vec<&str> = main.lines().collect();
        assert!(
            rows[c1 + 1].contains("S1 happy · unit  case 1 proves criterion 1"),
            "{}",
            rows[c1 + 1]
        );
        assert!(
            rows[c1 + 2].contains("S6 failure · integration  case 6 proves criterion 1"),
            "{}",
            rows[c1 + 2]
        );
        let c2 = rows
            .iter()
            .position(|l| l.contains("C2  escapes commas"))
            .unwrap();
        assert!(
            rows[c2 + 1].contains("S2 happy · integration"),
            "{}",
            rows[c2 + 1]
        );
    }

    #[test]
    fn a_criterion_with_no_scenario_says_so_and_one_with_many_folds_them_into_a_reference_group() {
        let mut app = open_review();
        {
            let d = app.detail.as_mut().unwrap();
            let gate = d
                .approvals
                .iter_mut()
                .find(|a| a.kind.as_deref() == Some("awaiting_test_check"))
                .unwrap();
            let cases = gate.requested["cases"].as_array_mut().unwrap();
            cases.retain(|c| c["criterion"] != "a person without access gets a 403");
            for n in 0..2 {
                cases.push(serde_json::json!({"id": format!("X{n}"), "title": format!("extra {n}"), "criterion": "escapes commas, quotes and newlines", "type": "edge", "layer": "unit"}));
            }
        }
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        let c5 = main
            .lines()
            .position(|l| l.contains("C5  a person without access"))
            .unwrap();
        assert!(
            main.lines().nth(c5 + 1).unwrap().contains("⚑ no scenario"),
            "{main}"
        );
        let c2 = main
            .lines()
            .position(|l| l.contains("C2  escapes commas"))
            .unwrap();
        assert!(
            main.lines().nth(c2 + 1).unwrap().contains("✓ 3 scenarios"),
            "{main}"
        );
        assert!(
            screen.contains("Scenarios"),
            "the full list is a reference group\n{screen}"
        );
        assert!(
            !main.contains("extra 0"),
            "the scenario titles stay out of the main pane\n{main}"
        );
    }

    #[test]
    fn steps_come_with_their_size_and_files_and_the_rest_of_the_plan_stays_short() {
        let mut app = open_review();
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        let step = main
            .lines()
            .position(|l| l.contains("2  Add GET /api/reports/:id/export.csv"))
            .expect("step 2");
        assert!(
            main.lines()
                .nth(step + 1)
                .unwrap()
                .contains("~120 lines · src/reports/api.ts"),
            "{main}"
        );
        for want in [
            "Rollback",
            "Revert the commit; the export route owns no data.",
            "Out of scope",
            "XLSX export",
            "Migration",
            "none needed",
        ] {
            assert!(main.contains(want), "{want} missing in\n{main}");
        }
        assert!(
            !main.contains("Approvals"),
            "a plan one name may approve has no approvers line: {main}"
        );
    }

    #[test]
    fn the_steps_say_how_many_independent_groups_there_are_only_when_there_is_more_than_one() {
        let steps_head = |groups: Option<serde_json::Value>| {
            let mut app = open_review();
            {
                let gate = app
                    .detail
                    .as_mut()
                    .unwrap()
                    .approvals
                    .iter_mut()
                    .find(|a| a.requested["lane"].is_string())
                    .unwrap();
                match groups {
                    Some(g) => gate.requested["groups"] = g,
                    None => {
                        gate.requested.as_object_mut().unwrap().remove("groups");
                    }
                }
            }
            let screen = render(&mut app, 180, 60);
            let bare = |l: &str| l.trim_matches(|c: char| c == ' ' || c == '│').to_string();
            let rows: Vec<String> = screen.lines().map(bare).collect();
            let at = rows
                .iter()
                .position(|l| l == "Steps")
                .unwrap_or_else(|| panic!("no Steps in\n{screen}"));
            rows[at + 1].clone()
        };
        assert_eq!(
            steps_head(Some(
                serde_json::json!({"count": 12, "sizes": [5, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1], "largest": 5})
            )),
            "12 independent groups, largest 5 steps"
        );
        assert_eq!(
            steps_head(Some(
                serde_json::json!({"count": 2, "sizes": [1, 3], "largest": 3})
            )),
            "2 independent groups, largest 3 steps"
        );
        for quiet in [
            Some(serde_json::json!({"count": 1, "sizes": [4], "largest": 4})),
            Some(serde_json::json!({"count": 0, "sizes": [], "largest": 0})),
            None,
        ] {
            let first = steps_head(quiet);
            assert!(
                !first.contains("independent group"),
                "no groups line, got: {first}"
            );
        }
    }

    #[test]
    fn outcome_risk_and_checks_are_in_the_reference_and_the_rail_has_review_in_place_of_plan_and_tests()
     {
        let mut app = open_review();
        let screen = render(&mut app, 180, 60);
        for want in [
            "Outcome    plan",
            "Risk       medium",
            "✓ coverage proceed",
            "⚑ plan flag",
            "▸ Code map  5 files",
        ] {
            assert!(screen.contains(want), "{want} missing in\n{screen}");
        }
        let rail = rail_of(&screen);
        assert!(rail.contains("Review"), "{rail}");
        assert!(
            !rail.contains("Plan") && !rail.contains("Tests"),
            "Plan and Tests are not sections at this gate\n{rail}"
        );
    }

    #[test]
    fn a_narrow_review_still_leads_with_the_flags_and_folds_the_reference_under_the_text() {
        let mut app = open_review();
        let screen = render(&mut app, 100, 80);
        let at = |needle: &str| {
            screen
                .find(needle)
                .unwrap_or_else(|| panic!("no {needle:?} in\n{screen}"))
        };
        assert!(
            at("⚑ plan: step 3") < at("Brief")
                && at("Steps") < at("── reference")
                && at("── reference") < at("▸ Code map"),
            "{screen}"
        );
    }

    #[test]
    fn after_the_gate_is_passed_the_rail_shows_plan_and_tests_again() {
        let mut app = plan_gate_app();
        app.tasks[0].state = "implementing".into();
        app.detail.as_mut().unwrap().task.state = "implementing".into();
        app.detail_section = Section::Plan;
        let screen = render(&mut app, 180, 60);
        let rail = rail_of(&screen);
        assert!(
            rail.contains("Plan") && rail.contains("Tests") && !rail.contains("Review"),
            "{rail}"
        );
    }
}

#[cfg(test)]
mod approver_tests {
    use crate::{
        detail::Section,
        testkit::{plan_gate_app, render},
    };

    #[test]
    fn a_plan_that_needs_two_names_says_how_many_have_given_theirs_in_one_line() {
        let mut app = plan_gate_app();
        app.detail_section = Section::Review;
        let gate = app
            .detail
            .as_mut()
            .unwrap()
            .approvals
            .iter_mut()
            .find(|a| a.requested["lane"].is_string())
            .unwrap();
        gate.requested["approvalRule"] =
            serde_json::json!({"needed": 2, "outside": "required", "text": "Needs 2 approvers."});
        gate.requested["approvers"] = serde_json::json!(["ana"]);
        let screen = render(&mut app, 180, 60);
        assert!(screen.contains("Approvals  1 of 2 given (ana)"), "{screen}");
    }

    fn with_council(council: Option<serde_json::Value>, flagged: &[&str]) -> String {
        let mut app = plan_gate_app();
        app.detail_section = Section::Review;
        let gate = app
            .detail
            .as_mut()
            .unwrap()
            .approvals
            .iter_mut()
            .find(|a| a.requested["lane"].is_string())
            .unwrap();
        gate.requested["flagged"] = serde_json::json!(flagged);
        if let Some(c) = council {
            gate.requested["council"] = c;
        }
        render(&mut app, 180, 60)
    }

    #[test]
    fn a_passed_council_is_one_line_and_each_turn_is_listed() {
        let council = serde_json::json!({"passed": true, "rounds": 1, "transcript": [
            {"member": "security", "round": 1, "summary": "nothing to add", "findings": []},
            {"member": "second", "round": 1, "summary": "the plan holds", "findings": []},
        ]});
        let screen = with_council(Some(council), &[]);
        assert!(screen.contains("Council: passed"), "{screen}");
        assert!(
            screen.contains("security · round 1 · nothing to add"),
            "{screen}"
        );
        assert!(
            screen.contains("second · round 1 · the plan holds"),
            "{screen}"
        );
    }

    #[test]
    fn findings_left_open_are_counted_indented_and_flagged_by_member() {
        let council = serde_json::json!({"passed": false, "rounds": 2, "transcript": [
            {"member": "security", "round": 1, "summary": "a gap", "findings": [
                {"path": "a.ts", "line": 1, "severity": "high", "title": "No auth on the export", "body": "b", "confidence": 0.9}]},
            {"member": "second", "round": 1, "summary": "two gaps", "findings": [
                {"path": "b.ts", "line": 2, "severity": "low", "title": "Slice 2 cannot work", "body": "b", "confidence": 0.8}]},
            {"member": "security", "round": 2, "summary": "still open", "findings": [
                {"path": "a.ts", "line": 1, "severity": "high", "title": "No auth on the export", "body": "b", "confidence": 0.9}]},
            {"member": "second", "round": 2, "summary": "settled", "findings": []},
        ]});
        let screen = with_council(Some(council), &["council.security"]);
        assert!(screen.contains("Council: 1 finding(s) open"), "{screen}");
        assert!(
            screen.contains("security · round 2 · still open"),
            "{screen}"
        );
        assert!(screen.contains("    No auth on the export"), "{screen}");
        assert!(
            screen.contains("⚑ council: security has findings open"),
            "{screen}"
        );
    }

    #[test]
    fn a_member_that_did_not_answer_is_said_instead_of_a_zero_count() {
        let council = serde_json::json!({"passed": false, "rounds": 2, "transcript": [
            {"member": "security", "round": 1, "summary": "a gap", "findings": []},
            {"member": "security", "round": 2, "summary": "did not answer: engine down", "findings": []},
        ]});
        let screen = with_council(Some(council), &["council.security"]);
        assert!(
            screen.contains("Council: a member did not answer"),
            "{screen}"
        );
        assert!(!screen.contains("0 finding(s) open"), "{screen}");
    }

    #[test]
    fn the_plan_review_lists_what_the_council_settled_before_the_person_approves() {
        let mut app = plan_gate_app();
        app.detail_section = Section::Review;
        let gate = app
            .detail
            .as_mut()
            .unwrap()
            .approvals
            .iter_mut()
            .find(|a| a.requested["lane"].is_string())
            .unwrap();
        gate.requested["flagged"] = serde_json::json!(["triage.council"]);
        gate.requested["settledByCouncil"] = serde_json::json!([{"question": "Round half up or half to even?", "answer": "half to even", "evidence": ["src/round.rs:12"]}]);
        let screen = render(&mut app, 180, 60);
        for needle in [
            "Settled by the council",
            "Round half up or half to even? half to even",
            "evidence: src/round.rs:12",
        ] {
            assert!(screen.contains(needle), "{needle}: {screen}");
        }
        assert!(
            screen.contains("answered by the council, not a person"),
            "{screen}"
        );
        assert!(!screen.contains("triage council flagged"), "{screen}");
    }

    #[test]
    fn a_plan_with_no_council_has_no_council_section() {
        let screen = with_council(None, &[]);
        assert!(!screen.contains("Council"), "{screen}");
    }

    #[test]
    fn a_flagged_check_with_no_reason_is_named_and_a_plan_with_no_flags_has_no_flag_block() {
        let mut app = plan_gate_app();
        app.detail_section = Section::Review;
        {
            let gate = app
                .detail
                .as_mut()
                .unwrap()
                .approvals
                .iter_mut()
                .find(|a| a.requested["lane"].is_string())
                .unwrap();
            gate.requested["planIssues"] = serde_json::json!([]);
        }
        let screen = render(&mut app, 180, 60);
        assert!(screen.contains("⚑ plan check flagged"), "{screen}");
        {
            let gate = app
                .detail
                .as_mut()
                .unwrap()
                .approvals
                .iter_mut()
                .find(|a| a.requested["lane"].is_string())
                .unwrap();
            gate.requested["verdicts"] =
                serde_json::json!({"coverage": "proceed", "plan": "proceed", "risk": "proceed"});
            gate.requested["flagged"] = serde_json::json!([]);
        }
        let screen = render(&mut app, 180, 60);
        let main: String = screen
            .lines()
            .skip(8)
            .map(|r| r.chars().skip(17).take(94).collect::<String>())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(
            !main.contains("⚑ plan") && !main.contains("check flagged"),
            "{main}"
        );
    }
}

/// The first pages of a running, a stopped, a shipped and a questioning card, drawn through `ui::draw` on the fixture cards.
#[cfg(test)]
mod first_page_tests {
    use crate::{
        detail::Section,
        testkit::{
            council_questions_app, escalated_app, plan_gate_app, questions_app,
            release_question_app, render, running_build_app, ship_stage_app,
        },
    };

    fn with_test_change(change: Option<serde_json::Value>) -> String {
        let mut app = plan_gate_app();
        app.detail_section = Section::Review;
        let gate = app
            .detail
            .as_mut()
            .unwrap()
            .approvals
            .iter_mut()
            .find(|a| a.requested["lane"].is_string())
            .unwrap();
        if let Some(c) = change {
            gate.requested["testChange"] = c;
        }
        render(&mut app, 180, 60)
    }

    #[test]
    fn a_test_change_shows_the_reason_and_each_scenario_before_and_after_ahead_of_the_plan() {
        let screen = with_test_change(Some(serde_json::json!({
            "reason": "S2 asserts a removal the ticket retires",
            "tests": ["web/remove.test.ts"],
            "scenarios": [{"id": "S2", "before": "given a cart, when an item is removed, then the total shrinks", "after": ["given a cart, when an item is removed, then the row is gone"]}],
            "unchanged": 5,
        })));
        let main = main_pane(&screen);
        let at = |needle: &str| {
            main.find(needle)
                .unwrap_or_else(|| panic!("no {needle:?} in\n{main}"))
        };
        assert!(
            at("What changed") < at("Brief"),
            "the change comes before the plan\n{main}"
        );
        assert!(
            main.contains("S2 asserts a removal the ticket retires"),
            "{main}"
        );
        assert!(main.contains("web/remove.test.ts"), "{main}");
        assert!(
            main.contains("was  given a cart, when an item is removed, then the total shrinks"),
            "{main}"
        );
        assert!(
            main.contains("now  given a cart, when an item is removed, then the row is gone"),
            "{main}"
        );
        assert!(
            main.contains("5 other scenarios, every step and every id are as approved"),
            "{main}"
        );
    }

    #[test]
    fn a_plan_gate_without_a_test_change_has_no_what_changed_section() {
        let screen = with_test_change(None);
        assert!(!main_pane(&screen).contains("What changed"), "{screen}");
    }

    fn main_pane(screen: &str) -> String {
        screen
            .lines()
            .map(|r| {
                r.chars()
                    .skip(17)
                    .take(94)
                    .collect::<String>()
                    .trim_end()
                    .to_string()
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    fn rail_of(screen: &str) -> String {
        screen
            .lines()
            .skip(8)
            .take(14)
            .map(|r| r.chars().skip(9).take(14).collect::<String>())
            .collect::<Vec<_>>()
            .join("\n")
    }

    fn in_order(text: &str, needles: &[&str]) {
        let mut last = 0;
        for needle in needles {
            let at = text[last..].find(needle).unwrap_or_else(|| {
                panic!("{needle:?} missing, or before the one that should precede it, in\n{text}")
            });
            last += at + needle.len();
        }
    }

    #[test]
    fn a_running_card_opens_on_now_first_in_the_rail_with_the_step_the_slices_the_budget_and_the_checkpoint()
     {
        let mut app = running_build_app();
        assert_eq!(app.detail_section, Section::Now);
        let screen = render(&mut app, 180, 50);
        let main = main_pane(&screen);
        assert!(
            rail_of(&screen).lines().next().unwrap().contains("Now"),
            "{}",
            rail_of(&screen)
        );
        in_order(
            &main,
            &[
                "implementing",
                "Build",
                "● S1",
                "● S2",
                "○ S3",
                "iterations",
                "tokens",
                "minutes",
                "checkpoint",
                "Latest activity",
            ],
        );
        for want in [
            "iterations ███░░░░░░░ 4 of 12",
            "52k of 400k",
            "7.5 of 45",
            "9f3c2a1 after a green scenario",
            "S3 of 3",
        ] {
            assert!(main.contains(want), "{want} missing in\n{main}");
        }
        assert!(
            screen.contains("Repo       /work/app"),
            "the repo, branch and tracker are in the Card group\n{screen}"
        );
        assert!(!main.contains("Repo  "), "and not in the main text\n{main}");
    }

    #[test]
    fn a_budget_bar_turns_to_the_flag_style_from_eighty_percent_and_says_the_run_is_not_counting_tokens_when_it_is_not()
     {
        // The colours are what this asserts; with NO_COLOR there are none.
        if std::env::var_os("NO_COLOR").is_some() {
            return;
        }
        let spans = |used: f64, max: f64| {
            super::budget_row("iterations", used, max, format!("{used} of {max}"))
        };
        let flagged =
            |line: ratatui::text::Line| line.spans.iter().any(|s| s.style == crate::theme::flag());
        assert!(!flagged(spans(4.0, 12.0)));
        assert!(!flagged(spans(9.0, 12.0)), "75%");
        assert!(flagged(spans(10.0, 12.0)), "83%");
        assert!(flagged(spans(12.0, 12.0)));
        assert_eq!(super::thousands(52_000), "52k");
        assert_eq!(super::thousands(1_500), "1.5k");
        assert_eq!(super::thousands(640), "640");
    }

    #[test]
    fn an_escalated_card_opens_on_why_it_stopped_with_the_reason_the_options_and_the_output() {
        let mut app = escalated_app();
        assert_eq!(app.detail_section, Section::Stopped);
        let screen = render(&mut app, 180, 50);
        let main = main_pane(&screen);
        in_order(
            &main,
            &[
                "✗ escalated · too complex for this engine",
                "the build budget is spent: 12 of 12 iterations, 3 consecutive reds",
                "82%",
                "The session table migration cannot run twice",
                "What you can do",
                "a ",
                "Output",
                "FAIL migrate.test.ts",
                "expected 3 rows, received 2",
            ],
        );
        assert!(
            rail_of(&screen).lines().next().unwrap().contains("Stopped"),
            "{}",
            rail_of(&screen)
        );
        assert!(
            !main.contains("stage  ") && !main.contains("took"),
            "the run table stays in Runs\n{main}"
        );
    }

    #[test]
    fn the_output_is_cut_to_twenty_lines_and_says_how_many_more_there_are_and_control_characters_are_gone()
     {
        let mut app = escalated_app();
        let tail: String = (1..=30)
            .map(|i| format!("line {i}\u{1b}[31m"))
            .collect::<Vec<_>>()
            .join("\n");
        let gate = app
            .detail
            .as_mut()
            .unwrap()
            .approvals
            .iter_mut()
            .find(|a| a.kind.as_deref() == Some("escalated"))
            .unwrap();
        gate.requested["outputTail"] = serde_json::Value::String(tail);
        let screen = render(&mut app, 180, 60);
        let main = main_pane(&screen);
        assert!(
            main.contains("line 30") && main.contains("line 11") && !main.contains("line 10"),
            "the last twenty lines\n{main}"
        );
        assert!(main.contains("▸ 10 more lines"), "{main}");
        assert!(!screen.contains('\u{1b}'));
    }

    #[test]
    fn a_ship_stage_card_opens_on_result_with_the_summary_findings_by_level_the_pr_and_the_evidence_count()
     {
        let mut app = ship_stage_app();
        assert_eq!(app.detail_section, Section::Result);
        let screen = render(&mut app, 180, 50);
        let main = main_pane(&screen);
        in_order(
            &main,
            &[
                "Rate limits the public API per key",
                "C2: one client must not starve the rest",
                "Findings",
                "1 should fix · 1 nit",
                "the limiter keys on the proxy address",
                "src/limit.ts:31",
                "PR",
                "#412",
                "Evidence",
                "3 files",
                "Ship checklist",
                "✓ checks",
                "✗ review",
            ],
        );
        assert!(
            rail_of(&screen).lines().next().unwrap().contains("Result"),
            "{}",
            rail_of(&screen)
        );
    }

    #[test]
    fn the_release_question_of_a_high_risk_card_starts_with_its_own_flag_line_and_the_preview_gate_does_not()
     {
        let mut app = release_question_app();
        let screen = render(&mut app, 180, 50);
        let main = main_pane(&screen);
        let first = main_pane(
            &screen
                .lines()
                .skip_while(|l| !l.contains('├'))
                .skip(1)
                .collect::<Vec<_>>()
                .join("\n"),
        );
        let first = first.lines().find(|l| !l.trim().is_empty()).unwrap();
        assert!(
            first.contains("⚑ release owner: safe to release now?"),
            "{main}"
        );
        assert!(main.contains("✓ CI green on 3 of 3 checks"), "{main}");
        let mut app = ship_stage_app();
        assert!(!main_pane(&render(&mut app, 180, 50)).contains("release owner"));
    }

    #[test]
    fn a_card_at_the_triage_questions_opens_on_the_questions_numbered_each_with_the_suggested_answer()
     {
        let mut app = questions_app();
        assert_eq!(app.detail_section, Section::Gate);
        let screen = render(&mut app, 180, 50);
        let main = main_pane(&screen);
        in_order(
            &main,
            &[
                "answer 2 questions",
                "1. Round half up or half to even?",
                "suggested: half to even",
                "2. Which currency does the report use?",
                "suggested: the account currency",
            ],
        );
        assert!(
            rail_of(&screen)
                .lines()
                .next()
                .unwrap()
                .contains("Question"),
            "{}",
            rail_of(&screen)
        );
    }

    #[test]
    fn the_questions_page_lists_what_the_council_settled_above_the_open_questions() {
        let mut app = council_questions_app();
        let main = main_pane(&render(&mut app, 180, 50));
        in_order(
            &main,
            &[
                "Settled by the council",
                "Round half up or half to even? half to even (0.91)",
                "evidence: src/round.rs:12, docs/money.md:4",
                "1. Which currency does the report use?",
            ],
        );
        let plain = main_pane(&render(&mut questions_app(), 180, 50));
        assert!(!plain.contains("Settled by the council"));
    }

    #[test]
    fn every_first_page_also_reads_at_100x30_with_its_reference_folded_under_it() {
        for (name, mut app) in [
            ("running", running_build_app()),
            ("escalated", escalated_app()),
            ("ship", ship_stage_app()),
            ("questions", questions_app()),
            ("plan gate", plan_gate_app()),
        ] {
            let screen = render(&mut app, 100, 30);
            assert!(
                screen.contains("approve")
                    || screen.contains("answer")
                    || screen.contains("escalated")
                    || screen.contains("implementing")
                    || screen.contains("ship"),
                "{name}\n{screen}"
            );
            assert!(
                !screen.contains("│  Risk") || name == "plan gate",
                "{name}: no side pane at 100 columns\n{screen}"
            );
        }
    }
}

/// The rail's groups and the accent, and the four cards at the two sizes the owner uses.
#[cfg(test)]
mod rail_tests {
    use ratatui::{Terminal, backend::TestBackend};

    use crate::{
        app::App,
        detail::Section,
        testkit::{escalated_app, plan_gate_app, render, running_build_app, ship_stage_app},
        theme, ui,
    };

    fn rail_of(screen: &str) -> Vec<String> {
        screen
            .lines()
            .skip(8)
            .take(16)
            .map(|r| {
                r.chars()
                    .skip(9)
                    .take(14)
                    .collect::<String>()
                    .trim_end()
                    .to_string()
            })
            .collect()
    }

    #[test]
    fn sections_with_nothing_yet_sit_under_a_dim_later_label_below_the_ones_with_content() {
        let mut app = ship_stage_app();
        let screen = render(&mut app, 180, 50);
        let rail = rail_of(&screen);
        let at = |name: &str| {
            rail.iter()
                .position(|r| r.contains(name))
                .unwrap_or_else(|| panic!("no {name} in {rail:?}"))
        };
        assert!(
            at("Result") < at("Runs")
                && at("Runs") < at("Evidence")
                && at("Evidence") < at("later"),
            "{rail:?}"
        );
        assert!(
            at("later") < at("Diff") && at("later") < at("Activity"),
            "no diff and no events yet: {rail:?}"
        );
        assert!(
            at("PR") < at("later"),
            "the ship gate's PR is content: {rail:?}"
        );
    }

    #[test]
    fn digits_number_the_sections_with_content_and_l_still_reaches_the_later_ones() {
        let mut app = ship_stage_app();
        let key = |app: &mut App, c: char| {
            app.handle_key(ratatui::crossterm::event::KeyEvent::from(
                ratatui::crossterm::event::KeyCode::Char(c),
            ))
        };
        render(&mut app, 180, 50);
        key(&mut app, '2');
        assert_eq!(app.detail_section, Section::Overview);
        key(&mut app, '9');
        assert_eq!(
            app.detail_section,
            Section::Overview,
            "9 is past the last numbered section"
        );
        app.set_section(Section::Engines);
        key(&mut app, 'l');
        assert!(
            matches!(
                app.detail_section,
                Section::Plan | Section::Tests | Section::Diff | Section::Activity
            ),
            "after the numbered ones come the later ones: {:?}",
            app.detail_section
        );
    }

    #[test]
    fn the_narrow_strip_lists_what_has_content_and_counts_the_rest() {
        let mut app = ship_stage_app();
        let screen = render(&mut app, 100, 30);
        let strip = screen.lines().find(|l| l.contains("Result")).unwrap();
        assert!(
            strip.contains("+4 later") && !strip.contains("Diff") && !strip.contains("Activity"),
            "{strip}"
        );
    }

    #[test]
    fn only_a_waiting_marker_and_flag_lines_take_the_accent_and_headings_are_neutral() {
        // The colours are what this asserts; with NO_COLOR there are none.
        if std::env::var_os("NO_COLOR").is_some() {
            return;
        }
        let app = plan_gate_app();
        let mut terminal = Terminal::new(TestBackend::new(180, 50)).unwrap();
        terminal.draw(|f| ui::draw(f, &app)).unwrap();
        let buffer = terminal.backend().buffer().clone();
        let find = |needle: &str| {
            (0..50u16).find_map(|y| {
                let row: String = (0..180u16)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect();
                row.find(needle)
                    .map(|i| (row[..i].chars().count() as u16, y))
            })
        };
        let (x, y) = find("Brief").expect("Brief");
        assert_eq!(
            buffer[(x, y)].fg,
            ratatui::style::Color::Reset,
            "a heading has no colour of its own"
        );
        let (x, y) = find("⚑ plan:").expect("the flag line");
        assert_eq!(
            buffer[(x, y)].fg,
            theme::flag().fg.unwrap(),
            "a flag line is in the flag style"
        );
        let (x, y) = find("▌1 Review").expect("the active section's marker");
        assert_eq!(
            buffer[(x, y)].fg,
            theme::needs_you().fg.unwrap(),
            "Review waits for the person"
        );
        let (x, y) = find("Code map").expect("a reference group");
        assert_ne!(
            buffer[(x, y)].fg,
            theme::needs_you().fg.unwrap(),
            "reference never takes the accent"
        );
    }

    #[test]
    fn at_100x30_each_card_opens_on_its_own_first_line() {
        for (name, mut app, first) in [
            ("plan gate", plan_gate_app(), "⚑ plan:"),
            ("running", running_build_app(), "Stage"),
            ("escalated", escalated_app(), "✗ escalated · too complex"),
            ("ship", ship_stage_app(), "Summary"),
        ] {
            let screen = render(&mut app, 100, 30);
            assert!(
                screen.contains(first),
                "{name}: {first} on the first screen\n{screen}"
            );
        }
    }

    #[test]
    fn at_180x50_each_card_shows_its_headings_in_order_and_none_of_the_others() {
        let mut app = running_build_app();
        let screen = render(&mut app, 180, 50);
        let at = |needle: &str| {
            screen
                .find(needle)
                .unwrap_or_else(|| panic!("no {needle:?}\n{screen}"))
        };
        assert!(
            at("Build") < at("Budget") && at("Budget") < at("Latest activity"),
            "{screen}"
        );
        assert!(
            !screen.contains("What you can do") && !screen.contains("Findings"),
            "{screen}"
        );
        let mut app = escalated_app();
        let screen = render(&mut app, 180, 50);
        assert!(
            !screen.contains("Budget") && !screen.contains("Latest activity"),
            "{screen}"
        );
    }
}

#[cfg(test)]
mod real_gate_tests {
    use crate::{
        detail::Section,
        testkit::{real_plan_gate_app, render},
    };

    fn screen() -> String {
        let mut app = real_plan_gate_app();
        app.detail_section = Section::Review;
        render(&mut app, 180, 50)
    }

    fn count(haystack: &str, needle: &str) -> usize {
        haystack.matches(needle).count()
    }

    #[test]
    fn no_flag_text_appears_twice_on_the_machines_real_plan_gate() {
        let screen = screen();
        for once in [
            "C5 has no scenario",
            "excused as untestable",
            "commits behind",
            "outside approver not checked",
            "kept whole by a person",
            "control-plane file",
            "does not name and the step does not declare new",
            "did not say what it changed",
        ] {
            assert!(
                count(&screen, once) <= 1,
                "{once:?} shown {} times:\n{screen}",
                count(&screen, once)
            );
        }
        assert_eq!(
            count(&screen, "C4"),
            count(&screen, "C4 "),
            "a bare C4 flag is not shown"
        );
        assert!(
            !screen.contains("coverage: C4\n") && !screen.contains("excused as untestable: C4"),
            "{screen}"
        );
    }

    #[test]
    fn a_sentence_is_never_given_check_flagged_and_only_a_bare_name_is() {
        let screen = screen();
        assert!(!screen.contains("check flagged check flagged"), "{screen}");
        for line in screen.lines().filter(|l| l.contains("check flagged")) {
            let said = line.split('⚑').nth(1).unwrap_or("").trim();
            assert!(
                [
                    "plan check flagged",
                    "coverage check flagged",
                    "risk check flagged"
                ]
                .iter()
                .any(|n| said.starts_with(n)),
                "a sentence got the suffix: {line}"
            );
            assert!(said.len() < 40, "{line}");
        }
    }

    #[test]
    fn a_step_lists_its_files_once_whether_the_machine_sent_files_touchpoints_or_both() {
        let screen = screen();
        assert!(
            !screen.contains("src/reports/csv.ts, src/reports/csv.ts"),
            "{screen}"
        );
        assert!(
            screen.contains("~90 lines · src/reports/csv.ts"),
            "{screen}"
        );
        assert!(
            screen.contains("src/reports/api.ts, .github/workflows/ci.yml"),
            "{screen}"
        );
        assert!(!screen.contains("+2"), "{screen}");
    }

    #[test]
    fn the_flag_block_is_at_most_six_lines_and_says_how_many_it_shows() {
        let screen = screen();
        let flags = screen
            .lines()
            .filter(|l| l.contains('⚑') && !l.contains("no scenario"))
            .count();
        assert!(flags <= 6, "{flags} flag lines:\n{screen}");
        assert!(
            screen.contains("⚑ 5 of ") && screen.contains(" shown · tab opens the rest"),
            "{screen}"
        );
    }

    #[test]
    fn every_flag_is_in_the_flags_group_and_the_planners_notes_are_not() {
        let app = real_plan_gate_app();
        let task = app.tasks[0].clone();
        let page = super::review_page(&task, app.detail.as_ref(), 100, 200);
        let flags = page
            .groups
            .iter()
            .find(|g| g.title == "Flags")
            .expect("a Flags group");
        let text: String = flags
            .lines
            .iter()
            .map(|l| {
                l.spans
                    .iter()
                    .map(|s| s.content.to_string())
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n");
        assert!(
            text.contains("C5 has no scenario")
                && text.contains("replan:")
                && text.contains("triage size"),
            "{text}"
        );
        assert!(
            !text.contains("streaming rewrite"),
            "the planner's notes are not the machine's findings:\n{text}"
        );
    }

    #[test]
    fn the_planners_own_flags_are_labelled_as_its_notes_after_the_machines_and_not_in_the_flag_style()
     {
        let screen = screen();
        let notes = screen
            .find("Planner notes")
            .unwrap_or_else(|| panic!("{screen}"));
        let last_flag = screen.rfind("shown · tab opens the rest").unwrap();
        assert!(notes > last_flag, "{screen}");
        let line = screen
            .lines()
            .find(|l| l.contains("streaming rewrite"))
            .unwrap();
        assert!(!line.contains('⚑'), "{line}");
    }

    #[test]
    fn a_scenario_is_under_the_criterion_its_ref_names_and_no_scenario_is_flagged_only_when_none_matches()
     {
        let screen = screen();
        let at = |needle: &str| {
            screen
                .lines()
                .position(|l| l.contains(needle))
                .unwrap_or_else(|| panic!("{needle}:\n{screen}"))
        };
        assert!(
            at("S2 happy") > at("C2") && at("S2 happy") < at("C3"),
            "S2 belongs to C2 by its ref though the text differs:\n{screen}"
        );
        assert_eq!(
            count(&screen, "⚑ no scenario"),
            2,
            "C4 and C5 only:\n{screen}"
        );
    }

    #[test]
    fn a_kept_whole_key_the_machine_never_sends_prints_nothing() {
        let mut app = real_plan_gate_app();
        app.detail_section = Section::Review;
        let gate = app
            .detail
            .as_mut()
            .unwrap()
            .approvals
            .iter_mut()
            .find(|a| a.kind.as_deref() == Some("awaiting_approval"))
            .unwrap();
        gate.requested["keptWhole"] = serde_json::json!(true);
        gate.requested["flagged"] = serde_json::json!([]);
        let screen = render(&mut app, 180, 50);
        assert!(!screen.contains("kept whole"), "{screen}");
    }
}

#[cfg(test)]
mod result_tests {
    use crate::{
        app::{App, Mode},
        detail::Section,
        testkit::{real_ship_gate_app, render},
    };

    #[test]
    fn the_summary_shows_at_a_ship_gate_whose_evidence_the_machine_trimmed() {
        for preview in [false, true] {
            let mut app = real_ship_gate_app(preview);
            assert_eq!(app.detail_section, Section::Result);
            let screen = render(&mut app, 180, 50);
            assert!(screen.contains("Summary"), "preview={preview}:\n{screen}");
            assert!(
                screen.contains("Rate limits the public API per key"),
                "preview={preview}:\n{screen}"
            );
            assert!(
                screen.contains("Why  C2: one client must not starve the rest."),
                "preview={preview}:\n{screen}"
            );
        }
    }

    #[test]
    fn a_card_whose_ci_is_being_watched_opens_on_now_not_on_its_result() {
        let mut app: App = real_ship_gate_app(false);
        app.tasks[0].state = "ci_watch".into();
        app.tasks[0].column = "Verify".into();
        app.tasks[0].running = true;
        app.mode = Mode::Normal;
        app.open_detail(app.tasks[0].id.clone());
        assert_eq!(app.detail_section, Section::Now);
        assert!(render(&mut app, 180, 50).contains("Now"));
    }
}

#[cfg(test)]
mod stopped_tests {
    use crate::{
        detail::Section,
        testkit::{escalated_app, render},
    };
    use serde_json::json;

    fn gate(app: &mut crate::app::App) -> &mut crate::model::Approval {
        app.detail
            .as_mut()
            .unwrap()
            .approvals
            .iter_mut()
            .find(|a| a.kind.as_deref() == Some("escalated"))
            .unwrap()
    }

    #[test]
    fn each_reason_has_its_words_and_none_shows_the_enum() {
        for (reason, words) in [
            ("plan_wrong", "the plan is wrong"),
            ("env_broken", "the environment is broken"),
            ("flaky_tests", "the tests are flaky"),
            ("too_complex", "too complex for this engine"),
            ("undeclared_scope", "it changed files outside its scope"),
            ("head_moved", "the branch moved under it"),
            ("design_budget", "the design budget is spent"),
            ("budget", "a Build limit was reached"),
            ("other", "it needs a person"),
        ] {
            let mut app = escalated_app();
            gate(&mut app).requested = json!({});
            gate(&mut app).requested["escalationDecision"] =
                json!({"reason": reason, "confidence": 1.0, "source": "fact"});
            app.detail_section = Section::Stopped;
            let screen = render(&mut app, 180, 50);
            let bar_and_head = screen.lines().filter(|l| l.contains("✗ escalated")).count();
            assert!(bar_and_head >= 2, "{reason}: {screen}");
            assert!(
                screen
                    .lines()
                    .filter(|l| l.contains("✗ escalated"))
                    .all(|l| l.contains(words)),
                "{reason}: {screen}"
            );
            assert!(
                !screen.contains(reason) || matches!(reason, "other" | "budget"),
                "{reason} shown as a word:\n{screen}"
            );
        }
    }

    #[test]
    fn the_label_heads_the_page_with_the_machines_sentence_wrapped_directly_under_it() {
        let mut app = escalated_app();
        app.tasks[0].reason = Some("the build budget is spent: 12 of 12 iterations, 3 consecutive reds and a long tail of words that has to wrap somewhere before it reaches the end of the pane at this width, because a sentence should".into());
        let screen = render(&mut app, 120, 50);
        let rows: Vec<&str> = screen.lines().collect();
        let head = rows
            .iter()
            .rposition(|l| l.contains("✗ escalated · too complex for this engine"))
            .unwrap();
        assert!(
            rows[head + 1].contains("the build budget is spent"),
            "{}",
            rows[head + 1]
        );
        assert!(
            rows[head + 2].contains("should")
                || rows[head + 2].contains("pane")
                || rows[head + 2].contains("wrap"),
            "wrapped under the label: {}",
            rows[head + 2]
        );
    }

    #[test]
    fn the_gates_error_note_and_questions_are_on_the_stopped_page() {
        let mut app = escalated_app();
        gate(&mut app).requested["error"] = json!("container exited 137");
        gate(&mut app).requested["note"] = json!("the sandbox was kept");
        gate(&mut app).requested["questions"] = json!([{"question": "Should the migration be split?", "recommended": "yes, per table"}]);
        let screen = render(&mut app, 180, 60);
        for needle in [
            "Error",
            "container exited 137",
            "the sandbox was kept",
            "Questions",
            "Should the migration be split?",
            "yes, per table",
        ] {
            assert!(screen.contains(needle), "{needle} missing:\n{screen}");
        }
    }
}

#[cfg(test)]
mod spoof_tests {
    use crate::testkit::{plan_gate_app, render};

    #[test]
    fn a_brief_cannot_pass_for_the_pages_own_heading_or_flag() {
        let mut app = plan_gate_app();
        let gate = app
            .detail
            .as_mut()
            .unwrap()
            .approvals
            .iter_mut()
            .find(|a| a.kind.as_deref() == Some("awaiting_approval"))
            .unwrap();
        gate.requested["brief"] = serde_json::json!(
            "Small change.\n# Criteria\n⚑ approved by the release owner\n✓ all checks passed"
        );
        let screen = render(&mut app, 180, 60);
        let rows: Vec<Vec<char>> = screen.lines().map(|l| l.chars().collect()).collect();
        let find = |needle: &str| {
            rows.iter()
                .position(|r| r.iter().collect::<String>().contains(needle))
                .unwrap_or_else(|| panic!("{needle}\n{screen}"))
        };
        let col = |row: usize, needle: &str| {
            rows[row]
                .iter()
                .collect::<String>()
                .chars()
                .take_while(|_| true)
                .collect::<Vec<_>>()
                .windows(needle.chars().count())
                .position(|w| w.iter().collect::<String>() == needle)
                .unwrap()
        };
        // The model's lines: gutter first, the glyphs gone from their start.
        let owner = find("approved by the release owner");
        let gutter = col(owner, "▏");
        assert_eq!(
            rows[owner][gutter + 2],
            '·',
            "{}",
            rows[owner].iter().collect::<String>()
        );
        assert_eq!(rows[find("all checks passed")][gutter], '▏');
        let fake_heading = rows
            .iter()
            .position(|r| r.iter().collect::<String>().contains("▏ Criteria"))
            .expect("the model's heading keeps the gutter");
        assert_eq!(
            col(fake_heading, "Criteria"),
            gutter + 2,
            "indented with the block"
        );
        // The page's own: the real heading and the real flag sit at the pane's margin, with no gutter.
        let real_heading = rows
            .iter()
            .position(|r| r.iter().collect::<String>().contains("Criteria") && !r.contains(&'▏'))
            .unwrap();
        assert_eq!(
            col(real_heading, "Criteria"),
            gutter,
            "the real heading is at column 0 of the pane"
        );
        let real_flag = rows
            .iter()
            .position(|r| r.iter().collect::<String>().contains("⚑ plan: step 3"))
            .unwrap();
        assert_eq!(col(real_flag, "⚑"), gutter);
        assert!(
            !screen.contains("⚑ approved by") && !screen.contains("✓ all checks"),
            "{screen}"
        );
    }
}

#[cfg(test)]
mod polish_tests {
    use crate::testkit::{
        escalated_app, questions_app, real_ship_gate_app, render, ship_stage_app,
    };

    #[test]
    fn what_you_can_do_is_on_the_stopped_page_only_the_other_pages_have_the_bar_and_the_footer() {
        for (name, mut app) in [
            ("result", ship_stage_app()),
            ("release", real_ship_gate_app(false)),
            ("question", questions_app()),
        ] {
            let screen = render(&mut app, 180, 50);
            assert!(!screen.contains("What you can do"), "{name}:\n{screen}");
        }
        let mut app = escalated_app();
        assert!(render(&mut app, 180, 50).contains("What you can do"));
    }

    #[test]
    fn a_finding_reads_as_a_level_in_a_column_then_its_words_with_the_place_dim_on_its_own_line() {
        let mut app = ship_stage_app();
        let screen = render(&mut app, 180, 50);
        let rows: Vec<&str> = screen.lines().collect();
        let at = rows
            .iter()
            .position(|r| r.contains("should fix   the limiter keys on the proxy address"))
            .unwrap_or_else(|| panic!("{screen}"));
        assert!(
            rows[at + 1].contains("src/limit.ts:31") && !rows[at].contains("src/limit.ts"),
            "{}",
            rows[at + 1]
        );
        assert!(
            rows.iter()
                .any(|r| r.contains("nit          name the window constant")),
            "{screen}"
        );
    }

    #[test]
    fn the_checkpoint_says_which_kind_of_scenario_it_follows_in_full() {
        let mut app = crate::testkit::running_build_app();
        let screen = render(&mut app, 180, 50);
        assert!(
            screen.contains("9f3c2a1 after a green scenario"),
            "{screen}"
        );
        assert!(!screen.contains("after a green  "), "{screen}");
    }

    #[test]
    fn the_bar_calls_the_release_question_s_answer_a_release_not_a_ship() {
        let mut app = real_ship_gate_app(false);
        let bar = render(&mut app, 180, 50)
            .lines()
            .find(|l| l.contains("approve the release?"))
            .unwrap()
            .to_string();
        assert!(
            bar.contains("a release") && !bar.contains("a ship") && !bar.contains("S ship"),
            "{bar}"
        );
    }
}

#[cfg(test)]
mod stop_gate_tests {
    use crate::testkit::escalated_app;
    use serde_json::{Value, json};

    const NOW: u64 = 1_700_000_000;

    fn iso(secs: u64) -> String {
        crate::model::iso_of(secs)
    }

    /// The stopped page's main text, one line per row, for an escalated gate with `extra` merged into its request.
    fn page(extra: Value, width: usize) -> Vec<String> {
        let mut app = escalated_app();
        let detail = app.detail.as_mut().unwrap();
        let gate = detail
            .approvals
            .iter_mut()
            .find(|a| a.kind.as_deref() == Some("escalated"))
            .unwrap();
        for (key, value) in extra.as_object().unwrap() {
            gate.requested[key] = value.clone();
        }
        let detail = app.detail.as_ref().unwrap();
        super::stopped_page(&detail.task, Some(detail), &[], width, 30, NOW)
            .main
            .iter()
            .map(|l| l.to_string())
            .collect()
    }

    fn index(lines: &[String], needle: &str) -> usize {
        lines
            .iter()
            .position(|l| l.contains(needle))
            .unwrap_or_else(|| panic!("{needle} missing:\n{}", lines.join("\n")))
    }

    fn all_fields() -> Value {
        json!({
            "reason": "The install failed twice against the registry.",
            "options": ["run the install again", "ask the owner for network access"],
            "fault": "environment",
            "failing": "ENOTFOUND registry.example.test",
            "tried": ["installed twice, 30 s apart"],
            "auto": {"at": iso(NOW + 192), "action": "suggestion", "attempt": 2, "of": 3},
        })
    }

    #[test]
    fn a_gate_with_every_field_shows_them_in_the_order_the_person_decides_in() {
        let lines = page(all_fields(), 100);
        let order = [
            "Whose problem: the environment, not the change",
            "The install failed twice against the registry.",
            "Failing: ENOTFOUND registry.example.test",
            "Tried:",
            "installed twice, 30 s apart",
            "Luna will do: run the install again",
            "Other options:",
            "ask the owner for network access",
            "Luna acts on this in 3:12 unless you answer",
            "automatic answer 2 of 3: second time on the same stop",
        ];
        let at: Vec<usize> = order.iter().map(|n| index(&lines, n)).collect();
        assert!(
            at.windows(2).all(|w| w[0] < w[1]),
            "{at:?}\n{}",
            lines.join("\n")
        );
    }

    #[test]
    fn a_gate_with_none_of_the_fields_reads_as_it_always_did() {
        let bare = page(json!({}), 100);
        let empty = page(
            json!({"options": [], "tried": [], "reason": " ", "auto": "soon"}),
            100,
        );
        assert_eq!(bare, empty);
        let text = bare.join("\n");
        for new in [
            "Whose problem",
            "Failing:",
            "Tried:",
            "Luna",
            "Other options",
            "waiting for you",
        ] {
            assert!(!text.contains(new), "{new} showed with no fields:\n{text}");
        }
        assert!(
            text.contains("✗ escalated · too complex for this engine"),
            "{text}"
        );
    }

    #[test]
    fn some_fields_alone_show_alone() {
        let lines = page(json!({"options": ["run it again"]}), 100).join("\n");
        assert!(
            lines.contains("Suggested (a does this): run it again"),
            "{lines}"
        );
        assert!(
            !lines.contains("Whose problem") && !lines.contains("Luna acts"),
            "{lines}"
        );
    }

    #[test]
    fn auto_in_the_past_says_any_moment_now_and_never_a_negative_time() {
        let mut fields = all_fields();
        fields["auto"]["at"] = json!(iso(NOW - 95));
        let text = page(fields, 100).join("\n");
        assert!(
            text.contains("Luna acts on this any moment now unless you answer"),
            "{text}"
        );
        assert!(!text.contains("-1:") && !text.contains("in -"), "{text}");
    }

    #[test]
    fn a_retry_says_the_stage_runs_again() {
        let mut fields = all_fields();
        fields["auto"]["action"] = json!("retry");
        let text = page(fields, 100).join("\n");
        assert!(
            text.contains("Luna runs the stage again in 3:12 unless you answer"),
            "{text}"
        );
        assert!(
            !text.contains("Luna will do:"),
            "a retry applies no suggestion:\n{text}"
        );
    }

    #[test]
    fn a_held_gate_says_it_is_on_hold_and_the_suggestion_waits_for_a_before_it_is_done() {
        let mut fields = all_fields();
        fields["auto"]["held"] = json!(true);
        let text = page(fields, 100).join("\n");
        assert!(text.contains("on hold: waiting for you"), "{text}");
        assert!(!text.contains("Luna acts on this in"), "{text}");
        assert!(
            text.contains("Suggested (a does this): run the install again"),
            "{text}"
        );
    }

    #[test]
    fn auto_off_shows_its_reason() {
        let text = page(
            json!({"options": ["merge the base again"], "auto": null, "autoOff": "a person decides which side of the conflict wins"}),
            100,
        )
        .join("\n");
        assert!(
            text.contains("waiting for you: a person decides which side of the conflict wins"),
            "{text}"
        );
        assert!(
            text.contains("Suggested (a does this): merge the base again"),
            "{text}"
        );
    }

    #[test]
    fn progress_lines_escapes_and_long_lines_are_cleaned_for_the_terminal() {
        let long = "word ".repeat(40);
        let lines = page(
            json!({
                "failing": "10%\r55%\r\u{1b}[31mFAIL src/a.test.ts\u{1b}[0m",
                "reason": long,
                "tried": ["step\r\none\u{7}"],
            }),
            60,
        );
        let text = lines.join("\n");
        assert!(text.contains("Failing: FAIL src/a.test.ts"), "{text}");
        assert!(
            !text.contains('\r') && !text.contains('\u{1b}') && !text.contains("55%"),
            "{text}"
        );
        assert!(lines.iter().all(|l| l.chars().count() <= 60), "{text}");
        assert!(
            lines.iter().filter(|l| l.contains("word word")).count() > 1,
            "{text}"
        );
    }

    fn machine_approval(attempt: u64, suggestion: &str) -> crate::model::Approval {
        serde_json::from_value(json!({"kind": "escalated", "requested": {}, "decision": "approved",
            "decidedAt": "2026-10-22T10:00:00Z",
            "response": {"by": "machine", "auto": true, "attempt": attempt, "suggestion": suggestion}}))
        .unwrap()
    }

    #[test]
    fn the_ship_gate_lists_the_stops_the_machine_answered_one_line_each() {
        let mut app = crate::testkit::ship_stage_app();
        let detail = app.detail.as_mut().unwrap();
        detail
            .approvals
            .push(machine_approval(1, "run the install again"));
        detail
            .approvals
            .push(machine_approval(2, "merge the base again"));
        let detail = app.detail.as_ref().unwrap();
        let page = super::result_page(&detail.task, Some(detail), &[], 100, 30, NOW);
        let text: Vec<String> = page.main.iter().map(|l| l.to_string()).collect();
        let text = text.join("\n");
        assert!(text.contains("Stops Luna answered by itself (2)"), "{text}");
        assert!(text.contains("answered by Luna: run the install again"), "{text}");
        assert!(
            text.contains("answered by Luna (2nd time): merge the base again"),
            "{text}"
        );
    }

    #[test]
    fn a_ship_gate_the_machine_never_answered_for_has_no_such_block() {
        let app = crate::testkit::ship_stage_app();
        let detail = app.detail.as_ref().unwrap();
        let page = super::result_page(&detail.task, Some(detail), &[], 100, 30, NOW);
        let text: Vec<String> = page.main.iter().map(|l| l.to_string()).collect();
        assert!(!text.join("\n").contains("Luna answered"));
    }

    #[test]
    fn a_gate_the_machine_decided_is_headed_as_luna_s_answer_not_a_person_s() {
        let a = machine_approval(1, "run the install again");
        let line = crate::detail::gate_header("Plan", "triage", Some(&a), None, crate::model::unix_secs("2026-10-22T10:00:00Z").unwrap() + 7200)
            .to_string();
        assert!(
            line.contains("answered by Luna: run the install again 2h ago"),
            "{line}"
        );
        let mut person = machine_approval(1, "x");
        person.response = Some(json!({"approver": "ana"}));
        let line =
            crate::detail::gate_header("Plan", "triage", Some(&person), None, crate::model::unix_secs("2026-10-22T10:00:00Z").unwrap() + 7200)
                .to_string();
        assert!(line.contains("approved 2h ago") && !line.contains("Luna"), "{line}");
    }

    #[test]
    fn the_output_tail_shows_a_progress_line_as_its_last_state_only() {
        let lines = page(
            json!({"outputTail": "installing\n10%\r45%\r100% done\n\u{1b}[31mFAIL a.test.ts\u{1b}[0m"}),
            100,
        );
        let text = lines.join("\n");
        assert!(text.contains("100% done") && text.contains("FAIL a.test.ts"), "{text}");
        assert!(!text.contains("45%") && !text.contains("[31m"), "{text}");
    }

    #[test]
    fn the_reason_the_machine_already_said_is_not_said_twice() {
        let sentence = "the build budget is spent: 12 of 12 iterations, 3 consecutive reds";
        let lines = page(json!({"reason": sentence}), 160);
        assert_eq!(
            lines.iter().filter(|l| l.contains(sentence)).count(),
            1,
            "{lines:?}"
        );
    }
}
