//! A stopped card's gate as the person reads it: what stopped, whose problem it is, what the machine suggests and when it
//! will act on that suggestion by itself. Every field is optional: a gate from before these fields, or from an older
//! machine, reads as an empty view and the pages show exactly what they did.

use serde_json::Value;

use crate::model::{Approval, unix_secs};

/// When and how the machine answers a gate by itself.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Auto {
    /// Unix seconds; None when the machine's time did not parse.
    pub at: Option<u64>,
    /// `suggestion` applies the first option, `retry` runs the stage again.
    pub retry: bool,
    pub attempt: u64,
    pub of: u64,
    pub held: bool,
}

/// What the machine wrote into an `escalated` gate's `requested`.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct GateView {
    pub reason: Option<String>,
    pub options: Vec<String>,
    pub fault: Option<String>,
    pub failing: Option<String>,
    pub tried: Vec<String>,
    pub auto: Option<Auto>,
    pub auto_off: Option<String>,
    /// The machine said something about its automatic answer, even if only `auto: null`.
    pub auto_declared: bool,
}

/// Escape sequences out (a colour, a title, a cursor move): what is left is the words.
fn strip_ansi(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars();
    while let Some(ch) = chars.next() {
        if ch != '\u{1b}' {
            out.push(ch);
            continue;
        }
        match chars.next() {
            // A control sequence ends at its first byte in `@`..`~`.
            Some('[') => {
                for next in chars.by_ref() {
                    if ('\u{40}'..='\u{7e}').contains(&next) {
                        break;
                    }
                }
            }
            // An operating-system command ends at BEL or at ESC `\`.
            Some(']') => {
                while let Some(next) = chars.next() {
                    if next == '\u{7}' {
                        break;
                    }
                    if next == '\u{1b}' {
                        chars.next();
                        break;
                    }
                }
            }
            _ => {}
        }
    }
    out
}

/// Each line as the terminal would have left it: a progress line that rewrote itself with a bare `\r` is only its last
/// state, and a `\r\n` is a plain line end.
fn unrewrite(text: &str) -> String {
    text.replace("\r\n", "\n")
        .split('\n')
        .map(|line| {
            line.split('\r')
                .rfind(|segment| !segment.trim().is_empty())
                .unwrap_or("")
        })
        .collect::<Vec<_>>()
        .join("\n")
}

/// One line of outside text: escapes gone, control characters and runs of blanks one space.
fn one_line(text: &str) -> String {
    crate::model::plain(&strip_ansi(&unrewrite(text)), 2_000)
}

fn text_of(value: &Value) -> Option<String> {
    value.as_str().map(one_line).filter(|text| !text.is_empty())
}

fn texts_of(value: &Value) -> Vec<String> {
    value
        .as_array()
        .map(|items| items.iter().filter_map(text_of).collect())
        .unwrap_or_default()
}

impl Auto {
    fn from_value(value: &Value) -> Option<Self> {
        value.as_object()?;
        Some(Auto {
            at: value["at"].as_str().and_then(unix_secs),
            retry: value["action"].as_str() == Some("retry"),
            attempt: value["attempt"].as_u64().unwrap_or(1),
            of: value["of"].as_u64().unwrap_or(0),
            held: value["held"].as_bool().unwrap_or(false),
        })
    }
}

impl GateView {
    pub(crate) fn from_requested(requested: &Value) -> Self {
        let auto = Auto::from_value(&requested["auto"]);
        let auto_off = text_of(&requested["autoOff"]);
        let auto_declared = auto.is_some()
            || requested.get("auto").is_some_and(Value::is_null)
            || auto_off.is_some();
        GateView {
            reason: text_of(&requested["reason"]),
            options: texts_of(&requested["options"]),
            fault: text_of(&requested["fault"]),
            failing: text_of(&requested["failing"]),
            tried: texts_of(&requested["tried"]),
            auto,
            auto_off,
            auto_declared,
        }
    }

    /// The machine's own answer to this stop: the first option.
    pub(crate) fn suggestion(&self) -> Option<&str> {
        self.options.first().map(String::as_str)
    }

    /// Nothing the new fields add is present.
    pub(crate) fn is_empty(&self) -> bool {
        *self == GateView::default()
    }
}

/// Whose problem the stop is, in a few plain words.
pub(crate) fn fault_words(fault: &str) -> String {
    match fault {
        "change" => "the change itself".to_string(),
        "base" => "the base branch, not the change".to_string(),
        "environment" => "the environment, not the change".to_string(),
        "harness" => "Luna itself, not the change".to_string(),
        "unknown" => "not known yet".to_string(),
        other => one_line(other),
    }
}

/// `3:12` until `at`, or `any moment now` once it is past: never a negative time.
pub(crate) fn countdown(at: u64, now: u64) -> String {
    if at <= now {
        return "any moment now".to_string();
    }
    let left = at - now;
    let (hours, minutes, seconds) = (left / 3600, (left % 3600) / 60, left % 60);
    if hours > 0 {
        format!("{hours}:{minutes:02}:{seconds:02}")
    } else {
        format!("{minutes}:{seconds:02}")
    }
}

/// `in 3:12`, or `any moment now` once it is past.
fn when(at: u64, now: u64) -> String {
    if at <= now {
        countdown(at, now)
    } else {
        format!("in {}", countdown(at, now))
    }
}

/// The line about the automatic answer: when the machine acts, that it is on hold, or why it waits for a person.
pub(crate) fn auto_line(view: &GateView, now: u64) -> Option<String> {
    if let Some(auto) = &view.auto {
        if auto.held {
            return Some("on hold: waiting for you".to_string());
        }
        let action = if auto.retry {
            "runs the stage again"
        } else {
            "acts on this"
        };
        let at = auto.at.map_or("by itself".to_string(), |at| when(at, now));
        return Some(format!("Luna {action} {at} unless you answer"));
    }
    match &view.auto_off {
        Some(why) => Some(format!("waiting for you: {why}")),
        None if view.auto_declared => Some("waiting for you".to_string()),
        None => None,
    }
}

/// `second time on the same stop`, from the second automatic answer on.
pub(crate) fn attempt_line(view: &GateView) -> Option<String> {
    let auto = view.auto.as_ref().filter(|a| a.attempt > 1)?;
    let which = match auto.attempt {
        2 => "second time".to_string(),
        3 => "third time".to_string(),
        4 => "fourth time".to_string(),
        n => format!("attempt {n}"),
    };
    let of = if auto.of > 0 {
        format!(" of {}", auto.of)
    } else {
        String::new()
    };
    Some(format!(
        "automatic answer {}{of}: {which} on the same stop",
        auto.attempt
    ))
}

/// The list row's note for a stopped card: the time left, or that it waits for a person. None when the machine said
/// nothing about its automatic answer.
pub(crate) fn row_note(view: &GateView, now: u64) -> Option<String> {
    match &view.auto {
        Some(auto) if !auto.held => Some(match auto.at {
            Some(at) => format!("acts {}", when(at, now)),
            None => "acts soon".to_string(),
        }),
        Some(_) => Some("waiting for you".to_string()),
        None if view.auto_declared => Some("waiting for you".to_string()),
        None => None,
    }
}

/// Text from a tool or a model for a terminal: escape sequences gone, a progress line that rewrote itself with `\r` kept
/// only as its last state, control characters spaces, trailing blanks cut, then wrapped to `width`.
pub(crate) fn clean_lines(text: &str, width: usize) -> Vec<String> {
    let text = strip_ansi(&unrewrite(text));
    let mut out = Vec::new();
    for line in text.split('\n') {
        let line = crate::text::sanitize(line, false);
        let line = line.trim_end();
        if line.trim().is_empty() {
            continue;
        }
        out.extend(crate::text::wrap(line, width, 0));
    }
    out
}

/// `answered by Luna: <suggestion>` for an approval the machine decided itself; None for a person's.
pub(crate) fn machine_answer(approval: &Approval) -> Option<String> {
    approval.decision.as_ref()?;
    let response = approval.response.as_ref()?;
    if response["by"].as_str() != Some("machine") && response["auto"].as_bool() != Some(true) {
        return None;
    }
    Some(answer_line(
        response["attempt"].as_u64(),
        text_of(&response["suggestion"]),
    ))
}

/// One line per stop the machine answered by itself, oldest first: from the decided approvals, and from the card's
/// `gate.auto_answered` events when no approval says so (a machine that wrote only events).
pub(crate) fn answered_stops(detail: &crate::model::TaskDetail) -> Vec<String> {
    let from_approvals: Vec<String> = detail.approvals.iter().filter_map(machine_answer).collect();
    if !from_approvals.is_empty() {
        return from_approvals;
    }
    detail
        .events
        .iter()
        .filter(|e| e.kind == "gate.auto_answered")
        .map(|e| event_answer(&e.payload))
        .collect()
}

/// A `gate.auto_answered` event's payload (`attempt`, `of`, `suggestion`) in words.
pub(crate) fn event_answer(payload: &Value) -> String {
    answer_line(payload["attempt"].as_u64(), text_of(&payload["suggestion"]))
}

/// `answered by Luna (2nd time): <suggestion>`.
fn answer_line(attempt: Option<u64>, suggestion: Option<String>) -> String {
    let nth = match attempt {
        Some(n) if n > 1 => format!(" ({} time)", ordinal(n)),
        _ => String::new(),
    };
    match suggestion {
        Some(suggestion) => format!("answered by Luna{nth}: {suggestion}"),
        None => format!("answered by Luna{nth}"),
    }
}

/// `2nd`, `3rd`, `11th`.
fn ordinal(n: u64) -> String {
    let suffix = match (n % 100, n % 10) {
        (11..=13, _) => "th",
        (_, 1) => "st",
        (_, 2) => "nd",
        (_, 3) => "rd",
        _ => "th",
    };
    format!("{n}{suffix}")
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const NOW: u64 = 1_700_000_000;

    fn view(requested: Value) -> GateView {
        GateView::from_requested(&requested)
    }

    fn with_auto(auto: Value) -> GateView {
        view(json!({ "auto": auto }))
    }

    fn iso(secs: u64) -> String {
        crate::model::iso_of(secs)
    }

    #[test]
    fn a_gate_with_every_field_reads_into_the_view() {
        let v = view(json!({
            "reason": "install failed twice",
            "options": ["run the install again", "ask for help"],
            "fault": "environment",
            "failing": "ENOTFOUND registry",
            "tried": ["installed twice, 30 s apart"],
            "auto": {"at": iso(NOW + 192), "action": "suggestion", "attempt": 2, "of": 3},
        }));
        assert_eq!(v.reason.as_deref(), Some("install failed twice"));
        assert_eq!(v.suggestion(), Some("run the install again"));
        assert_eq!(v.options.len(), 2);
        assert_eq!(v.fault.as_deref(), Some("environment"));
        assert_eq!(v.failing.as_deref(), Some("ENOTFOUND registry"));
        assert_eq!(v.tried, vec!["installed twice, 30 s apart".to_string()]);
        let auto = v.auto.as_ref().unwrap();
        assert_eq!(
            (auto.at, auto.retry, auto.attempt, auto.of, auto.held),
            (Some(NOW + 192), false, 2, 3, false)
        );
        assert!(!v.is_empty());
    }

    #[test]
    fn a_gate_with_none_of_the_fields_is_empty_and_says_nothing() {
        let v = view(json!({"escalationDecision": {"reason": "too_complex"}, "summary": "s"}));
        assert!(v.is_empty());
        assert_eq!(v.suggestion(), None);
        assert_eq!(auto_line(&v, NOW), None);
        assert_eq!(attempt_line(&v), None);
        assert_eq!(row_note(&v, NOW), None);
        assert_eq!(view(Value::Null), GateView::default());
    }

    #[test]
    fn fields_of_the_wrong_type_or_empty_are_left_out() {
        let v = view(
            json!({"reason": 4, "options": ["", "  ", 7, "go on"], "fault": "", "failing": " ", "tried": "no", "auto": "soon"}),
        );
        assert_eq!(v.reason, None);
        assert_eq!(v.options, vec!["go on".to_string()]);
        assert_eq!(v.fault, None);
        assert_eq!(v.failing, None);
        assert!(v.tried.is_empty());
        assert_eq!(v.auto, None);
    }

    #[test]
    fn the_suggestion_is_the_first_option_cleaned() {
        let v = view(json!({"options": ["run it\u{1b}[31m again\r\n", "other"]}));
        assert_eq!(v.suggestion(), Some("run it again"));
    }

    #[test]
    fn each_fault_has_a_short_plain_label() {
        for (fault, words) in [
            ("change", "the change itself"),
            ("base", "the base branch, not the change"),
            ("environment", "the environment, not the change"),
            ("harness", "Luna itself, not the change"),
            ("unknown", "not known yet"),
        ] {
            assert_eq!(fault_words(fault), words);
        }
        assert_eq!(fault_words("gremlins\u{7}"), "gremlins");
    }

    #[test]
    fn the_countdown_is_minutes_and_seconds_and_never_negative() {
        assert_eq!(countdown(NOW + 192, NOW), "3:12");
        assert_eq!(countdown(NOW + 5, NOW), "0:05");
        assert_eq!(countdown(NOW + 3_725, NOW), "1:02:05");
        assert_eq!(countdown(NOW, NOW), "any moment now");
        assert_eq!(countdown(NOW - 40, NOW), "any moment now");
    }

    #[test]
    fn auto_in_the_future_counts_down_and_in_the_past_says_any_moment_now() {
        let soon =
            with_auto(json!({"at": iso(NOW + 192), "action": "suggestion", "attempt": 1, "of": 3}));
        assert_eq!(
            auto_line(&soon, NOW).as_deref(),
            Some("Luna acts on this in 3:12 unless you answer")
        );
        assert_eq!(row_note(&soon, NOW).as_deref(), Some("acts in 3:12"));
        // The same view a minute on: the line follows the clock.
        assert_eq!(
            auto_line(&soon, NOW + 60).as_deref(),
            Some("Luna acts on this in 2:12 unless you answer")
        );

        let late =
            with_auto(json!({"at": iso(NOW - 90), "action": "suggestion", "attempt": 1, "of": 3}));
        assert_eq!(
            auto_line(&late, NOW).as_deref(),
            Some("Luna acts on this any moment now unless you answer")
        );
        assert_eq!(row_note(&late, NOW).as_deref(), Some("acts any moment now"));
        assert!(!auto_line(&late, NOW).unwrap().contains('-'));
    }

    #[test]
    fn a_retry_says_it_runs_the_stage_again() {
        let v = with_auto(json!({"at": iso(NOW + 192), "action": "retry", "attempt": 1, "of": 2}));
        assert_eq!(
            auto_line(&v, NOW).as_deref(),
            Some("Luna runs the stage again in 3:12 unless you answer")
        );
    }

    #[test]
    fn a_held_gate_waits_for_the_person_whatever_the_clock_says() {
        let v = with_auto(
            json!({"at": iso(NOW + 192), "action": "suggestion", "attempt": 1, "of": 3, "held": true}),
        );
        assert_eq!(
            auto_line(&v, NOW).as_deref(),
            Some("on hold: waiting for you")
        );
        assert_eq!(row_note(&v, NOW).as_deref(), Some("waiting for you"));
    }

    #[test]
    fn auto_off_gives_its_reason_and_the_row_waits_for_you() {
        let v = view(json!({"auto": null, "autoOff": "no suggestion the machine can apply"}));
        assert_eq!(
            auto_line(&v, NOW).as_deref(),
            Some("waiting for you: no suggestion the machine can apply")
        );
        assert_eq!(row_note(&v, NOW).as_deref(), Some("waiting for you"));
        // `auto: null` with no reason still means nobody will act.
        let bare = view(json!({"auto": null}));
        assert_eq!(auto_line(&bare, NOW).as_deref(), Some("waiting for you"));
        assert_eq!(row_note(&bare, NOW).as_deref(), Some("waiting for you"));
    }

    #[test]
    fn an_auto_time_that_does_not_parse_still_says_the_machine_acts() {
        let v = with_auto(json!({"at": "soonish", "action": "suggestion", "attempt": 1, "of": 3}));
        assert_eq!(
            auto_line(&v, NOW).as_deref(),
            Some("Luna acts on this by itself unless you answer")
        );
        assert_eq!(row_note(&v, NOW).as_deref(), Some("acts soon"));
    }

    #[test]
    fn the_attempt_shows_from_the_second_time_on() {
        let first =
            with_auto(json!({"at": iso(NOW), "action": "suggestion", "attempt": 1, "of": 3}));
        assert_eq!(attempt_line(&first), None);
        let second =
            with_auto(json!({"at": iso(NOW), "action": "suggestion", "attempt": 2, "of": 3}));
        assert_eq!(
            attempt_line(&second).as_deref(),
            Some("automatic answer 2 of 3: second time on the same stop")
        );
        let fifth =
            with_auto(json!({"at": iso(NOW), "action": "suggestion", "attempt": 5, "of": 6}));
        assert_eq!(
            attempt_line(&fifth).as_deref(),
            Some("automatic answer 5 of 6: attempt 5 on the same stop")
        );
    }

    #[test]
    fn progress_lines_collapse_to_their_last_state_and_escapes_go() {
        let raw =
            "step one\n10%\r50%\r100% done\r\n\u{1b}[31mred\u{1b}[0m text\u{1b}]0;title\u{7}\n\n";
        assert_eq!(
            clean_lines(raw, 80),
            vec!["step one", "100% done", "red text"]
        );
    }

    #[test]
    fn a_trailing_carriage_return_keeps_the_line_before_it() {
        assert_eq!(
            clean_lines("downloading 40%\r", 80),
            vec!["downloading 40%"]
        );
    }

    #[test]
    fn long_lines_wrap_to_the_width() {
        let lines = clean_lines("aaa bbb ccc ddd eee fff", 8);
        assert!(lines.len() > 1, "{lines:?}");
        assert!(lines.iter().all(|l| l.chars().count() <= 8), "{lines:?}");
        assert_eq!(lines.join(" "), "aaa bbb ccc ddd eee fff");
    }

    fn approval(decision: Value, response: Value) -> Approval {
        serde_json::from_value(json!({"kind": "escalated", "requested": {}, "decision": decision, "response": response}))
            .unwrap()
    }

    #[test]
    fn an_approval_the_machine_answered_reads_as_luna_s() {
        let a = approval(
            json!("approved"),
            json!({"by": "machine", "auto": true, "attempt": 1, "suggestion": "run the install again"}),
        );
        assert_eq!(
            machine_answer(&a).as_deref(),
            Some("answered by Luna: run the install again")
        );
        let again = approval(
            json!("approved"),
            json!({"by": "machine", "auto": true, "attempt": 2, "suggestion": "run the install again"}),
        );
        assert_eq!(
            machine_answer(&again).as_deref(),
            Some("answered by Luna (2nd time): run the install again")
        );
        let bare = approval(json!("approved"), json!({"by": "machine", "auto": true}));
        assert_eq!(machine_answer(&bare).as_deref(), Some("answered by Luna"));
    }

    #[test]
    fn a_person_s_approval_is_not_the_machine_s() {
        assert_eq!(
            machine_answer(&approval(json!("approved"), json!({"approver": "ana"}))),
            None
        );
        assert_eq!(
            machine_answer(&approval(json!("approved"), Value::Null)),
            None
        );
        // Not decided yet: nobody answered.
        assert_eq!(
            machine_answer(&approval(Value::Null, json!({"by": "machine"}))),
            None
        );
    }

    fn detail(approvals: Value, events: Value) -> crate::model::TaskDetail {
        serde_json::from_value(json!({
            "task": crate::testkit::task_json("aaaaaaaa1111", "t", "awaiting_ship", "Ship", json!({})),
            "stageRuns": [], "artifacts": [], "approvals": approvals, "events": events,
        }))
        .unwrap()
    }

    fn event(kind: &str, payload: Value) -> Value {
        json!({"id": "x", "taskId": "aaaaaaaa1111", "kind": kind, "payload": payload, "at": "2026-11-03T10:11:12.000Z"})
    }

    #[test]
    fn the_stops_the_machine_answered_are_one_line_each_from_the_approvals() {
        let d = detail(
            json!([
                {"kind": "escalated", "requested": {}, "decision": "approved", "response": {"by": "machine", "auto": true, "attempt": 1, "suggestion": "run the install again"}},
                {"kind": "escalated", "requested": {}, "decision": "approved", "response": {"approver": "ana"}},
                {"kind": "escalated", "requested": {}, "decision": "approved", "response": {"by": "machine", "auto": true, "attempt": 2, "suggestion": "merge the base again"}},
                {"kind": "escalated", "requested": {}, "decision": null},
            ]),
            json!([]),
        );
        assert_eq!(
            answered_stops(&d),
            vec![
                "answered by Luna: run the install again".to_string(),
                "answered by Luna (2nd time): merge the base again".to_string(),
            ]
        );
    }

    #[test]
    fn without_such_approvals_the_events_say_what_the_machine_answered() {
        let d = detail(
            json!([]),
            json!([
                event(
                    "gate.auto_answered",
                    json!({"attempt": 1, "of": 3, "suggestion": "run the install again", "signature": "abc"})
                ),
                event("stage.started", json!({"stage": "x"})),
                event(
                    "gate.auto_answered",
                    json!({"attempt": 2, "of": 3, "suggestion": "run the install again\u{1b}[31m", "signature": "abc"})
                ),
            ]),
        );
        assert_eq!(
            answered_stops(&d),
            vec![
                "answered by Luna: run the install again".to_string(),
                "answered by Luna (2nd time): run the install again".to_string(),
            ]
        );
    }

    #[test]
    fn approvals_win_over_events_so_a_stop_is_not_counted_twice() {
        let d = detail(
            json!([{"kind": "escalated", "requested": {}, "decision": "approved", "response": {"by": "machine", "auto": true, "attempt": 1, "suggestion": "go on"}}]),
            json!([event(
                "gate.auto_answered",
                json!({"attempt": 1, "of": 3, "suggestion": "go on"})
            )]),
        );
        assert_eq!(
            answered_stops(&d),
            vec!["answered by Luna: go on".to_string()]
        );
    }

    #[test]
    fn the_plan_history_reads_a_machine_answer_as_luna_s() {
        let d = detail(
            json!([{"kind": "awaiting_approval", "requested": {}, "decision": "approved", "decidedAt": "2026-10-22T10:05:00Z",
                "response": {"by": "machine", "auto": true, "suggestion": "go on"}}]),
            json!([]),
        );
        assert_eq!(
            crate::model::plan_history(&d),
            vec!["10:05  answered by Luna: go on".to_string()]
        );
    }

    #[test]
    fn a_card_the_machine_never_answered_has_none() {
        assert!(answered_stops(&detail(json!([]), json!([]))).is_empty());
    }

    #[test]
    fn unix_secs_is_what_the_view_reads_the_time_with() {
        assert_eq!(unix_secs(&iso(NOW)), Some(NOW));
    }
}
