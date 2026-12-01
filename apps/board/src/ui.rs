//! Drawing. Reads the app and never changes it.

use std::{
    env,
    time::{SystemTime, UNIX_EPOCH},
};

use ratatui::{
    Frame,
    layout::{Constraint, Layout, Rect},
    style::{Color, Modifier, Style, Stylize},
    text::{Line, Span},
    widgets::{Block, BorderType, Clear, List, ListItem, ListState, Padding, Paragraph, Wrap},
};
use serde_json::Value;
use tui_textarea::TextArea;

use crate::detail::{self, DetailView};
use crate::digest::{self, DigestState};
use crate::inbox::{self, InboxState, Split};
use crate::keys::{self, Avail, HelpRow, Scope};
use crate::pulls::{self, PrKey, PrSplit, PullsState};
use crate::slack::{self, SlackKey, SlackSplit, SlackState};
use crate::text::{self, cells};
use crate::theme;
use crate::{
    app::{App, Density, FloorState, GroupBy, Mode, View},
    model::{
        COLUMNS, EngineInfo, JiraIssueHit, Look, Metrics, PullRequest, REPO_COLOUR_SLOTS,
        SLACK_PRIORITIES, SlackItem, SlackMetrics, Task, TaskEvent, age, age_secs, fmt_ms, fmt_pct,
        fmt_usd, now_secs, repo_colour_slot, sla_targets, spend_p90, unix_secs,
    },
};

pub(crate) use crate::theme::{
    ACCENT, BASE, BLUE, GREEN, LAVENDER, MUTED, PEACH, RED, SELECTED_BG, SUBTEXT0, SURFACE0,
    SURFACE1, YELLOW, c,
};

/// Narrowest a full column may get; below it the board collapses and then drops columns.
const MIN_COLUMN_WIDTH: u16 = 20;
/// Widest a full column grows; a wider screen keeps the leftover as margin.
const MAX_COLUMN_WIDTH: u16 = 44;
/// Width of a collapsed column: wide enough for its header bar (`Ship 1 ⏸1`), not its cards.
const FOLD_WIDTH: u16 = 14;

/// The role a card's look is drawn in, everywhere it shows: the board card, the task view's border, bar and rail.
pub(crate) fn look_style(look: Look) -> Style {
    match look {
        Look::Escalated => theme::lost(),
        Look::NeedsYou | Look::Stale => theme::needs_you(),
        Look::Working => theme::working(),
        Look::Paused => theme::paused(),
        Look::Queued | Look::Draft | Look::Watching => theme::label(),
        Look::Done => theme::done(),
        Look::Archived => theme::dim(),
    }
}

pub(crate) fn look_color(look: Look) -> Color {
    look_style(look).fg.unwrap_or(Color::Reset)
}

pub(crate) fn look_glyph(look: Look) -> &'static str {
    match look {
        Look::Escalated => "✗",
        Look::NeedsYou => "⏸",
        Look::Stale => "⌛",
        Look::Working => spinner(),
        Look::Queued => "…",
        Look::Paused => "⏳",
        Look::Watching => "◌",
        Look::Draft => "○",
        Look::Done => "✓",
        Look::Archived => "–",
    }
}

/// A four-frame spinner for running stages, advancing every quarter second.
fn spinner() -> &'static str {
    const FRAMES: [&str; 4] = ["◐", "◓", "◑", "◒"];
    let millis = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    FRAMES[(millis / 250 % 4) as usize]
}

fn selection_style() -> Style {
    if env::var_os("NO_COLOR").is_some() {
        Style::new().add_modifier(Modifier::REVERSED)
    } else {
        Style::new().bg(SELECTED_BG)
    }
}

pub fn draw(frame: &mut Frame, app: &App) {
    let [header, body, footer] = Layout::vertical([
        Constraint::Length(1),
        Constraint::Min(0),
        Constraint::Length(1),
    ])
    .areas(frame.area());

    frame.render_widget(header_line(app), header);
    if let Some(floor) = app
        .floor
        .as_ref()
        .filter(|_| app.active_view() == Some(View::Floor))
    {
        render_floor(frame, body, floor);
        frame.render_widget(footer_line(app, footer.width), footer);
        if let Mode::ConfirmBase {
            repo,
            base,
            dockerfile,
        } = &app.mode
        {
            let repo = crate::model::plain(repo, 200);
            let (title, heading, details) = match dockerfile {
                Some(line) => (
                    " Approve Dockerfile build ",
                    format!("approve the Dockerfile build of {repo}?"),
                    vec![
                        crate::model::plain(line, 200),
                        "builds with network access".to_string(),
                        "No secrets or credentials reach it; every other container keeps default-deny egress."
                            .to_string(),
                    ],
                ),
                None => (
                    " Approve base image ",
                    format!("approve the base image of {repo}?"),
                    vec![
                        format!("image {}", crate::model::plain(base, 200)),
                        "It runs with the stage's credential.".to_string(),
                    ],
                ),
            };
            render_confirm_details(frame, title, &heading, &details, PEACH);
        }
        if matches!(app.mode, Mode::Help { .. }) {
            render_help(frame, app);
        }
        return;
    }
    if let Some(digest) = app.digest.as_ref().filter(|_| {
        app.active_view() == Some(View::Digest)
            && matches!(app.mode, Mode::Normal | Mode::Help { .. })
    }) {
        render_digest(frame, body, app, digest);
        frame.render_widget(footer_line(app, footer.width), footer);
        if matches!(app.mode, Mode::Help { .. }) {
            render_help(frame, app);
        }
        return;
    }
    if let Some(inbox) = app.inbox.as_ref().filter(|_| {
        app.active_view() == Some(View::Inbox)
            && matches!(
                app.mode,
                Mode::Normal | Mode::ConfirmApproveAll(_) | Mode::Help { .. }
            )
    }) {
        render_inbox(frame, body, app, inbox);
        frame.render_widget(footer_line(app, footer.width), footer);
        if let Mode::ConfirmApproveAll(ids) = &app.mode {
            render_note(
                frame,
                " Approve them all? ",
                &format!(
                    "{} ticket(s) in Approve get a yes, each with no guidance.  y / n",
                    ids.len()
                ),
            );
        }
        if matches!(app.mode, Mode::Help { .. }) {
            render_help(frame, app);
        }
        return;
    }
    if let Some(state) = app.tickets.as_ref().filter(|_| {
        app.active_view() == Some(View::Tickets)
            && matches!(
                app.mode,
                Mode::Normal | Mode::Help { .. } | Mode::Command { .. }
            )
    }) {
        render_tickets(frame, body, app, state);
        frame.render_widget(footer_line(app, footer.width), footer);
        if matches!(app.mode, Mode::Help { .. }) {
            render_help(frame, app);
        }
        return;
    }
    if let Some(state) = app.compliance.as_ref().filter(|_| {
        app.active_view() == Some(View::Compliance)
            && matches!(
                app.mode,
                Mode::Normal
                    | Mode::Help { .. }
                    | Mode::Command { .. }
                    | Mode::EditCompliance { .. }
                    | Mode::CompliancePick { .. }
            )
    }) {
        render_compliance(frame, body, app, state);
        frame.render_widget(footer_line(app, footer.width), footer);
        if let Mode::CompliancePick { repos, cursor, .. } = &app.mode {
            render_compliance_pick(frame, repos, *cursor);
        }
        if let Mode::EditCompliance { area, vim, .. } = &app.mode {
            render_compliance_editor(frame, app, area, vim);
        }
        if matches!(app.mode, Mode::Help { .. }) {
            render_help(frame, app);
        }
        return;
    }
    if let Some(state) = app.economy.as_ref().filter(|_| {
        app.active_view() == Some(View::Economy)
            && matches!(
                app.mode,
                Mode::Normal | Mode::Help { .. } | Mode::ConfirmMask { .. }
            )
    }) {
        render_economy(frame, body, app, state);
        frame.render_widget(footer_line(app, footer.width), footer);
        if let Mode::ConfirmMask { pack, units, .. } = &app.mode {
            let units: Vec<String> = units.iter().map(|u| crate::model::plain(u, 80)).collect();
            render_confirm_details(
                frame,
                " Approve tool mask ",
                &format!("mask these tools for {}?", crate::model::plain(pack, 80)),
                &[
                    units.join(", "),
                    "The pack will not be offered them again.".to_string(),
                ],
                PEACH,
            );
        }
        if matches!(app.mode, Mode::Help { .. }) {
            render_help(frame, app);
        }
        return;
    }
    if let Some(state) = app.backlog.as_ref().filter(|_| {
        app.active_view() == Some(View::Backlog)
            && matches!(app.mode, Mode::Normal | Mode::Help { .. })
    }) {
        render_backlog(frame, body, app, state);
        frame.render_widget(footer_line(app, footer.width), footer);
        if matches!(app.mode, Mode::Help { .. }) {
            render_help(frame, app);
        }
        return;
    }
    if let Some(state) = app.pulls.as_ref().filter(|_| {
        app.active_view() == Some(View::Pulls) && {
            matches!(
                app.mode,
                Mode::Normal
                    | Mode::ConfirmMerge { .. }
                    | Mode::ConfirmClose { .. }
                    | Mode::ClonePrompt { .. }
                    | Mode::PrRepoFilter { .. }
                    | Mode::PrActions { .. }
                    | Mode::Help { .. }
            )
        }
    }) {
        render_pulls(frame, body, app, state);
        frame.render_widget(footer_line(app, footer.width), footer);
        match &app.mode {
            Mode::ConfirmMerge { repo, number } => {
                render_confirm_pr(
                    frame,
                    app,
                    repo,
                    *number,
                    " Merge? ",
                    "Merged the way the repo allows, and its branch is deleted.",
                    GREEN,
                );
            }
            Mode::ConfirmClose { repo, number } => {
                render_confirm_pr(
                    frame,
                    app,
                    repo,
                    *number,
                    " Close PR? ",
                    "Closed without merging. Its branch stays.",
                    RED,
                );
            }
            Mode::ClonePrompt {
                repo,
                query,
                all,
                cursor,
                ..
            } => render_clone_prompt(frame, repo, query, all, *cursor),
            Mode::PrRepoFilter { query, all, cursor } => {
                render_pr_repo_filter(frame, query, all, *cursor)
            }
            Mode::PrActions { cursor } => render_pr_actions(frame, app, *cursor),
            Mode::Help { .. } => render_help(frame, app),
            _ => {}
        }
        return;
    }
    if let Some(state) = app.slack.as_ref().filter(|_| {
        app.active_view() == Some(View::Slack) && {
            matches!(
                app.mode,
                Mode::Normal
                    | Mode::SlackSnooze { .. }
                    | Mode::SlackDismiss { .. }
                    | Mode::SlackPick { .. }
                    | Mode::SlackReply { .. }
                    | Mode::SlackTask { .. }
                    | Mode::SlackWatchAdd { .. }
                    | Mode::SlackActions { .. }
                    | Mode::Help { .. }
            )
        }
    }) {
        render_slack(frame, body, app, state);
        frame.render_widget(footer_line(app, footer.width), footer);
        if state.watches.is_some() {
            render_slack_watches(frame, app, state);
        }
        match &app.mode {
            Mode::SlackSnooze { cursor, .. } => render_slack_snooze(frame, *cursor),
            Mode::SlackDismiss { .. } => render_slack_dismiss(frame),
            Mode::SlackPick {
                id,
                relation,
                cursor,
            } => render_slack_pick(frame, app, id, *relation, *cursor),
            Mode::SlackReply {
                id,
                area,
                vim,
                nudge,
                ..
            } => render_slack_reply(frame, app, id, area, vim, *nudge),
            Mode::SlackTask { id, title, repo } => {
                render_slack_task(frame, app, id, title, repo.as_deref())
            }
            Mode::SlackWatchAdd { query, cursor } => {
                render_slack_watch_add(frame, app, query, *cursor)
            }
            Mode::SlackActions { cursor } => render_slack_actions(frame, app, *cursor),
            Mode::Help { .. } => render_help(frame, app),
            _ => {}
        }
        return;
    }
    render_board(frame, body, app);
    if !app.fold
        && let Some(note) = board_note(app, body.width)
    {
        // Right-aligned on the header; the indicator has priority, so the left side is cut with `…` where the two meet.
        let w = (note.width() as u16 + 1).min(header.width);
        let left = Rect {
            width: header.width - w,
            ..header
        };
        frame.render_widget(Clear, header);
        frame.render_widget(header_fit(app, left.width as usize), left);
        let rect = Rect {
            x: header.right() - w,
            width: w,
            ..header
        };
        frame.render_widget(
            note,
            Rect {
                x: rect.x + 1,
                width: w - 1,
                ..rect
            },
        );
    }
    frame.render_widget(footer_line(app, footer.width), footer);

    // A prompt, picker, editor or palette opened from the task view leaves the card on screen under it.
    let task_id = match &app.mode {
        Mode::Detail(id) | Mode::EnginePicker { id, .. } => Some(id.as_str()),
        _ => app.over_task(),
    };
    if let Some(task) = task_id.and_then(|id| app.task(id)) {
        let actions = keys::card_actions(app);
        let can = keys::card_action_help(app);
        let view = DetailView {
            task,
            detail: app.detail.as_ref(),
            section: app.detail_section,
            cursor: app.detail_cursor,
            scroll: &app.detail_scroll,
            prs: &app.prs.prs,
            diff: app.diff.as_ref().filter(|d| d.0 == task.id).map(|d| &d.1),
            viewport: &app.detail_viewport,
            follow: &app.detail_follow,
            engines: app.engine_catalog.as_ref(),
            tasks: &app.tasks,
            actions: &actions,
            can: &can,
            refs: &app.detail_refs,
            hits: &app.evidence_hits,
        };
        detail::render(
            frame,
            detail::popup_area(frame.area(), app.detail_full),
            &view,
        );
    }
    match &app.mode {
        Mode::EnginePicker { pack, cursor, .. } => {
            if let Some(Ok(catalog)) = &app.engine_catalog
                && let Some(pack) = catalog.packs.iter().find(|p| p.id == *pack)
            {
                render_engine_picker(frame, pack, &catalog.choices(pack), *cursor);
            }
        }
        Mode::Reason {
            id, approve, text, ..
        } => {
            let short = app
                .task(id)
                .map(|t| t.short_id().to_string())
                .unwrap_or_default();
            let (title, border) = if *approve {
                (
                    format!("guidance for the retry of #{short} (optional)"),
                    ACCENT,
                )
            } else if app.task(id).is_some_and(crate::keys::unposted_review) {
                (format!("review #{short} again — a note (optional)"), ACCENT)
            } else {
                (format!("send back #{short} — why?"), ACCENT)
            };
            let placeholder = if !text.is_empty() {
                None
            } else if *approve {
                enter_alone(app, id)
            } else {
                app.task(id)
                    .and_then(|t| reason_placeholder(&t.state))
                    .map(str::to_string)
            };
            if app.over_task().is_some() {
                render_prompt(
                    frame,
                    app,
                    &title,
                    text,
                    placeholder.as_deref().unwrap_or_default(),
                    "enter send · esc cancel",
                    border,
                );
            }
        }
        Mode::Reject { id, text, .. } => {
            let short = app
                .task(id)
                .map(|t| t.short_id().to_string())
                .unwrap_or_default();
            if app.over_task().is_some() {
                render_prompt(
                    frame,
                    app,
                    &format!("reject #{short} — why? (the card ends)"),
                    text,
                    "",
                    "enter reject · esc cancel",
                    RED,
                );
            }
        }
        Mode::EvidenceNote { id, text } => {
            let short = app
                .task(id)
                .map(|t| t.short_id().to_string())
                .unwrap_or_default();
            if app.over_task().is_some() {
                render_prompt(
                    frame,
                    app,
                    &format!("#{short} — why was the pack not useful?"),
                    text,
                    "",
                    "enter send · esc cancel",
                    PEACH,
                );
            }
        }
        Mode::Foreman(state) => render_foreman(frame, app, state),
        Mode::DesignReport { report, scroll, .. } => render_design_report(frame, report, *scroll),
        Mode::DesignBudget { .. } => render_confirm_box(
            frame,
            "Fresh design budget, or design off for this card?",
            " Design budget spent ",
            "y fresh budget · o design off · esc cancel",
            PEACH,
        ),
        Mode::TicketChat(state) => render_ticket_chat(frame, app, body, state),
        Mode::ConfirmApprove(held) => {
            if let Some(task) = app.task(&held.id) {
                render_approve(frame, &held.question, task);
            }
        }
        Mode::CoveragePicker(choice) => {
            if let Some(task) = app.task(&choice.id) {
                render_coverage_picker(frame, task, choice);
            }
        }
        Mode::ConfirmQuit => render_confirm_box(
            frame,
            &app.quit_question(),
            " Quit? ",
            "The machine keeps working; only the board closes.",
            PEACH,
        ),
        Mode::ConfirmDelete(id) => {
            if let Some(task) = app.task(id) {
                render_confirm(
                    frame,
                    task,
                    " Delete ticket? ",
                    "Its runs and history go too. Its worktree and branch stay.",
                );
            }
        }
        Mode::ConfirmAbort(id) => {
            if let Some(task) = app.task(id) {
                render_confirm(
                    frame,
                    task,
                    " Abort the running stage? ",
                    "The container is stopped and the ticket waits for you.",
                );
            }
        }
        Mode::ArchiveReason { id, cursor } => {
            if let Some(task) = app.task(id) {
                render_archive_reason(frame, task, *cursor);
            }
        }
        Mode::EditChoice(id) => {
            if let Some(task) = app.task(id) {
                render_edit_choice(frame, task, app.detail.as_ref());
            }
        }
        Mode::EscalationReason { id, cursor } => {
            if let Some(task) = app.task(id) {
                render_escalation_reason(frame, task, *cursor);
            }
        }
        Mode::RecordEdit { id, field, picks } => {
            if let Some(task) = app.task(id) {
                render_record_edit(frame, task, *field, picks);
            }
        }
        Mode::ConfirmWorktree(id) => {
            if let Some(task) = app.task(id) {
                render_confirm(
                    frame,
                    task,
                    " Kill the worktree? ",
                    "Removes its checkout from disk. The branch and its commits stay.",
                );
            }
        }
        Mode::EditTicket { id, area, vim }
        | Mode::Answer { id, area, vim }
        | Mode::EditCases { id, area, vim } => {
            let rect = centered(
                frame.area(),
                frame.area().width * 9 / 10,
                frame.area().height * 8 / 10,
            );
            frame.render_widget(Clear, rect);
            let (label, mode_color) = match vim.mode() {
                crate::vim::Mode::Normal => (" NORMAL ", ACCENT),
                crate::vim::Mode::Insert => (" INSERT ", GREEN),
            };
            let mut area = area.clone();
            if let Some(block) = area.block() {
                let mut block = block
                    .clone()
                    .border_type(BorderType::Rounded)
                    .border_style(Style::new().fg(c(mode_color)))
                    .title(Line::from(format!("· {} ", keys::editor_line(app))).fg(c(SUBTEXT0)))
                    .title_bottom(Line::from(label).bold().fg(c(mode_color)).left_aligned());
                if let Some(task) = app.task(id) {
                    block = block.title_bottom(
                        Line::from(format!(" {} ", task.column))
                            .bold()
                            .fg(c(look_color(task.look())))
                            .right_aligned(),
                    );
                }
                area.set_block(block);
            }
            area.set_cursor_line_style(Style::new().bg(c(SURFACE0)));
            area.set_selection_style(Style::new().bg(c(SURFACE1)));
            area.set_cursor_style(Style::new().bg(c(mode_color)).fg(c(BASE)));
            frame.render_widget(&area, rect);
        }
        Mode::EditPlan {
            id,
            plan_area,
            ticket_area,
            focus,
            plan_vim,
            ticket_vim,
        } => {
            let outer = centered(
                frame.area(),
                frame.area().width * 95 / 100,
                frame.area().height * 9 / 10,
            );
            frame.render_widget(Clear, outer);
            let [plan_rect, ticket_rect] =
                Layout::horizontal([Constraint::Percentage(54), Constraint::Percentage(46)])
                    .areas(outer);

            let paint = |area: &mut TextArea<'static>,
                         vim: &crate::vim::Vim,
                         pane: crate::app::PlanPane,
                         title: String| {
                let focused = *focus == pane;
                let (label, mode_color) = match vim.mode() {
                    crate::vim::Mode::Normal => (" NORMAL ", ACCENT),
                    crate::vim::Mode::Insert => (" INSERT ", GREEN),
                };
                let border = if focused { mode_color } else { SURFACE1 };
                if let Some(block) = area.block() {
                    let mut block = block
                        .clone()
                        .border_type(BorderType::Rounded)
                        .border_style(Style::new().fg(c(border)))
                        .title(title);
                    if focused {
                        block = block
                            .title(
                                Line::from(format!("· {} ", keys::editor_line(app)))
                                    .fg(c(SUBTEXT0)),
                            )
                            .title_bottom(
                                Line::from(label).bold().fg(c(mode_color)).left_aligned(),
                            );
                    }
                    area.set_block(block);
                }
                if focused {
                    area.set_cursor_line_style(Style::new().bg(c(SURFACE0)));
                    area.set_selection_style(Style::new().bg(c(SURFACE1)));
                    area.set_cursor_style(Style::new().bg(c(mode_color)).fg(c(BASE)));
                } else {
                    area.set_cursor_line_style(Style::new());
                    area.set_cursor_style(Style::new());
                }
            };

            let mut plan_area = plan_area.clone();
            paint(
                &mut plan_area,
                plan_vim,
                crate::app::PlanPane::Plan,
                " plan ".to_string(),
            );
            frame.render_widget(&plan_area, plan_rect);

            let mut ticket_area = ticket_area.clone();
            let ticket_title = app
                .task(id)
                .map(|t| format!(" ticket #{} ", t.short_id()))
                .unwrap_or_else(|| " ticket ".to_string());
            paint(
                &mut ticket_area,
                ticket_vim,
                crate::app::PlanPane::Ticket,
                ticket_title,
            );
            frame.render_widget(&ticket_area, ticket_rect);
        }
        Mode::Actions { cursor } => render_actions(frame, app, *cursor),
        Mode::RepoPicker {
            id,
            chat,
            query,
            all,
            cursor,
        } => {
            if *chat {
                render_repo_picker(frame, "repo to plan a ticket in", query, all, *cursor);
            } else if let Some(task) = app.task(id) {
                let title = format!("repo for #{} {}", task.short_id(), task.title);
                render_repo_picker(frame, &title, query, all, *cursor);
            }
        }
        Mode::ConfirmMany { action, ids } => render_note(
            frame,
            " Marked tickets ",
            &format!("{}  y / n", action.question(ids.len())),
        ),
        Mode::ConfirmApproveMany { ids, question, .. } => {
            render_approve_many(frame, app, ids, question)
        }
        Mode::ConfirmBase { .. } | Mode::ConfirmMask { .. } => {}
        Mode::JiraLink {
            id,
            query,
            hits,
            cursor,
        } => {
            if let Some(task) = app.task(id) {
                render_jira_link(frame, task, query, hits, *cursor);
            }
        }
        Mode::ConfirmJiraUnlink(id) => {
            if let Some(task) = app.task(id) {
                let key = task.jira_key().unwrap_or("the issue");
                render_confirm(
                    frame,
                    task,
                    &format!(" unlink {key}? "),
                    "The ticket forgets the issue; nothing changes in Jira.",
                );
            }
        }
        Mode::Help { .. } => render_help(frame, app),
        Mode::Command { text, pick } => render_completions(frame, text, *pick),
        _ => {}
    }
}

/// `line` cut to `max` cells: whole spans while they fit, the one that crosses the edge shortened with `…`.
fn clip_line(line: Line<'static>, max: usize) -> Line<'static> {
    if line.width() <= max {
        return line;
    }
    let mut spans: Vec<Span<'static>> = Vec::new();
    let mut used = 0;
    for span in line.spans {
        let w = span.width();
        if used + w <= max {
            used += w;
            spans.push(span);
            continue;
        }
        let rest = max - used;
        if rest > 0 {
            spans.push(Span::styled(
                text::ellipsis(&span.content, rest),
                span.style,
            ));
        }
        break;
    }
    Line::from(spans)
}

/// The header cut to `width` with the needs-you count kept: the whole line when it fits, else the count in place of the totals (and
/// before the offline text), and the app name goes last of all.
fn header_fit(app: &App, width: usize) -> Line<'static> {
    let full = header_line(app);
    if full.width() <= width {
        return full;
    }
    let waiting = app.tasks.iter().filter(|t| t.look().needs_person()).count();
    let need = Span::from(format!("  {waiting} need you"))
        .fg(c(if waiting > 0 { PEACH } else { SUBTEXT0 }))
        .bold();
    let mut spans = full.spans;
    if app.online {
        spans[1] = need.clone();
    } else {
        spans.insert(1, need.clone());
    }
    if spans[0].width() + need.width() > width {
        spans.remove(0);
    }
    clip_line(Line::from(spans), width)
}

fn header_line(app: &App) -> Line<'static> {
    let mut spans = vec![Span::from(" Luna TUI ").fg(c(BASE)).bg(c(ACCENT)).bold()];
    if app.online {
        let total = app.tasks.len();
        let running = app.tasks.iter().filter(|t| t.running).count();
        let queued = app.tasks.iter().filter(|t| t.queued).count();
        let waiting = app.tasks.iter().filter(|t| t.look().needs_person()).count();
        let queued_part = if queued > 0 {
            format!(" · {queued} queued")
        } else {
            String::new()
        };
        spans.push(
            Span::from(format!(
                "  {total} tickets · {running}{} running{queued_part} · {waiting} need you{}",
                app.slots
                    .as_ref()
                    .map_or(String::new(), |s| format!("/{}", s.max)),
                if app.marked.is_empty() {
                    String::new()
                } else {
                    format!(" · {} marked", app.marked.len())
                }
            ))
            .fg(c(SUBTEXT0)),
        );
    } else {
        spans.push(
            Span::from(format!(
                "  machine offline at {} · {} · retrying",
                app.machine_url(),
                app.offline_reason
            ))
            .fg(c(RED))
            .bold(),
        );
    }
    let overdue = app.overdue_count();
    if app.online && overdue > 0 {
        spans.push(
            Span::from(format!("  ‼ {overdue} overdue"))
                .fg(c(RED))
                .bold(),
        );
    }
    if app.slots.as_ref().is_some_and(|s| s.draining) {
        spans.push(Span::from("  [DRAINING]").fg(c(PEACH)).bold());
    }
    if app.needs_only {
        spans.push(Span::from("  [needs you only]").fg(c(PEACH)).bold());
    }
    if app.this_repo_only {
        spans.push(Span::from("  [this repo only]").fg(c(PEACH)).bold());
    }
    if !app.filter.trim().is_empty() {
        spans.push(
            Span::from(format!("  [filter: {}]", app.filter))
                .fg(c(ACCENT))
                .bold(),
        );
    }
    let tag = match app.active_view() {
        Some(View::Floor) => Some("  [floor]"),
        Some(View::Backlog) => Some("  [backlog]"),
        Some(View::Economy) => Some("  [economy]"),
        Some(View::Tickets) => Some("  [tickets]"),
        Some(View::Compliance) => Some("  [compliance]"),
        Some(View::Pulls) => Some("  [pulls]"),
        Some(View::Slack) => Some("  [slack]"),
        Some(View::Inbox | View::Digest) | None => None,
    };
    if let Some(tag) = tag {
        spans.push(Span::from(tag).fg(c(BLUE)).bold());
    }
    if app.fold {
        spans.push(Span::from("  [folded]").fg(c(BLUE)).bold());
    }
    Line::from(spans)
}

fn footer_line(app: &App, width: u16) -> Line<'static> {
    if let Some(toast) = &app.toast {
        let color = if toast.error { RED } else { GREEN };
        return Line::from(Span::from(format!(" {}", toast.text)).fg(c(color)).bold());
    }
    if let Some((prefix, seconds)) = app.which_key() {
        return which_key_line(prefix, &seconds);
    }

    match &app.mode {
        Mode::Adding(buf) => Line::from(vec![
            Span::from(" new ticket: ").fg(c(ACCENT)).bold(),
            Span::from(format!("{buf}▏")),
            Span::from("   enter create and edit · esc cancel").fg(c(SUBTEXT0)),
        ]),
        Mode::EditTicket { vim, .. }
        | Mode::EditCompliance { vim, .. }
        | Mode::Answer { vim, .. }
        | Mode::EditCases { vim, .. }
        | Mode::SlackReply { vim, .. } => {
            let save = match app.mode {
                Mode::Answer { .. } => "send answers",
                Mode::SlackReply { .. } => "send",
                _ => "save",
            };
            match vim.mode() {
                crate::vim::Mode::Normal => hint(&[
                    ("i/a/o", "insert"),
                    ("hjkl", "move"),
                    ("dd/x", "delete"),
                    ("ctrl+s", save),
                    ("esc", "cancel"),
                ]),
                crate::vim::Mode::Insert => hint(&[("esc", "normal mode"), ("ctrl+s", save)]),
            }
        }
        Mode::EditPlan {
            focus,
            plan_vim,
            ticket_vim,
            ..
        } => {
            let (vim, pane) = match focus {
                crate::app::PlanPane::Plan => (plan_vim, "plan"),
                crate::app::PlanPane::Ticket => (ticket_vim, "ticket"),
            };
            match vim.mode() {
                crate::vim::Mode::Normal => hint(&[
                    ("tab", "switch pane"),
                    ("i/a/o", "insert"),
                    ("hjkl", "move"),
                    ("ctrl+s", "save both"),
                    ("esc", "cancel"),
                ]),
                crate::vim::Mode::Insert => Line::from(vec![
                    Span::from(format!(" editing the {pane} "))
                        .fg(c(ACCENT))
                        .bold(),
                    Span::from("   esc normal mode · ctrl+s save both").fg(c(SUBTEXT0)),
                ]),
            }
        }
        Mode::Filter => Line::from(vec![
            Span::from(" filter: ").fg(c(ACCENT)).bold(),
            Span::from(format!("{}▏", app.filter)),
            Span::from("   enter keep · esc clear").fg(c(SUBTEXT0)),
        ]),
        // Over the task view the prompt is a box on the card; the footer keeps the two keys.
        Mode::Reason { .. } | Mode::Reject { .. } | Mode::EvidenceNote { .. }
            if app.over_task().is_some() =>
        {
            hint(&[("enter", "send"), ("esc", "cancel")])
        }
        Mode::Reason {
            id, approve, text, ..
        } => {
            let placeholder = if !text.is_empty() {
                None
            } else if *approve {
                enter_alone(app, id)
            } else {
                app.tasks
                    .iter()
                    .find(|t| t.id == *id)
                    .and_then(|t| reason_placeholder(&t.state))
                    .map(str::to_string)
            };
            let prompt = if *approve {
                " guidance for the retry (optional): "
            } else if app.task(id).is_some_and(crate::keys::unposted_review) {
                " review again, note (optional): "
            } else {
                " send back because: "
            };
            Line::from(vec![
                Span::from(prompt).fg(c(ACCENT)).bold(),
                Span::from(format!("{text}▏")),
                Span::from(placeholder.map(|p| format!(" {p}")).unwrap_or_default())
                    .fg(c(SUBTEXT0)),
                Span::from("   enter send · esc cancel").fg(c(SUBTEXT0)),
            ])
        }
        Mode::EvidenceNote { text, .. } => Line::from(vec![
            Span::from(" why was the pack not useful: ")
                .fg(c(PEACH))
                .bold(),
            Span::from(format!("{text}▏")),
            Span::from("   enter send · esc cancel").fg(c(SUBTEXT0)),
        ]),
        Mode::Reject { text, .. } => Line::from(vec![
            Span::from(" reject because: ").fg(c(RED)).bold(),
            Span::from(format!("{text}▏")),
            Span::from("   enter reject (the card ends) · esc cancel").fg(c(SUBTEXT0)),
        ]),
        Mode::ConfirmDelete(_)
        | Mode::ConfirmAbort(_)
        | Mode::ConfirmWorktree(_)
        | Mode::ConfirmQuit => hint(&[("y", "yes"), ("n", "no")]),
        Mode::DesignReport { .. } => {
            hint(&[("j/k", "scroll"), ("c", "make a card"), ("esc", "close")])
        }
        Mode::DesignBudget { .. } => hint(&[
            ("y", "fresh budget"),
            ("o", "design off"),
            ("esc", "cancel"),
        ]),
        Mode::Foreman(state) => match state.phase {
            crate::foreman::Phase::Typing => hint(&[("enter", "ask"), ("esc", "back")]),
            crate::foreman::Phase::Waiting => hint(&[("esc", "close")]),
            crate::foreman::Phase::Walk => hint(&[
                ("j/k", "move"),
                ("y", "run this one"),
                ("s", "skip"),
                ("i", "ask more"),
                ("esc", "close"),
            ]),
        },
        Mode::TicketChat(state) => {
            use crate::ticket_chat::Phase;
            match &state.phase {
                Phase::PickEngine => hint(&[
                    ("1/2", "pick"),
                    ("tab", "switch"),
                    ("enter", "start"),
                    ("esc", "cancel"),
                ]),
                Phase::Typing if state.choices.is_empty() => {
                    hint(&[("enter", "send"), ("pgup/pgdn", "scroll"), ("esc", "back")])
                }
                Phase::Typing => hint(&[
                    ("enter", "send"),
                    ("1-4", "pick (empty box)"),
                    ("pgup/pgdn", "scroll"),
                    ("esc", "back"),
                ]),
                Phase::Waiting => hint(&[("esc", "cancel the wait")]),
                Phase::Draft => hint(&[
                    ("y", "create"),
                    ("e", "create, then edit"),
                    ("n", "keep talking"),
                    ("esc", "close"),
                ]),
                Phase::Creating => hint(&[]),
                Phase::Created { .. } => hint(&[("y", "file in Jira"), ("n", "close")]),
                Phase::ConfirmDiscard => hint(&[("y", "discard"), ("n", "keep")]),
            }
        }
        Mode::ConfirmApprove(_) => hint(&[("y/enter", "approve"), ("n/esc", "cancel")]),
        Mode::CoveragePicker(_) => hint(&[
            ("space", "tick"),
            ("j/k", "move"),
            ("a", "all"),
            ("enter", "approve, excusing the ticked"),
            ("esc", "cancel"),
        ]),
        Mode::Actions { .. } | Mode::PrActions { .. } | Mode::SlackActions { .. } => {
            hint(&[("j/k", "move"), ("enter", "run"), ("esc", "close")])
        }
        Mode::RepoPicker { .. } => hint(&[
            ("type", "filter"),
            ("↑/↓", "move"),
            ("enter", "set"),
            ("esc", "cancel"),
        ]),
        Mode::ConfirmMerge { .. } => hint(&[("y", "merge"), ("n", "cancel")]),
        Mode::ConfirmClose { .. } => hint(&[("y", "close the PR"), ("n", "cancel")]),
        Mode::JiraLink { .. } => hint(&[
            ("type", "search from 3 chars"),
            ("↑/↓", "move"),
            ("enter", "link (row 0 creates)"),
            ("ctrl+n", "create"),
            ("esc", "cancel"),
        ]),
        Mode::RecordEdit { .. } => hint(&[
            ("j/k", "field"),
            ("h/l", "value"),
            ("enter", "send what changed"),
            ("esc", "cancel"),
        ]),
        Mode::ArchiveReason { .. } => hint(&[
            (
                &format!("j/k 1-{}", crate::model::ARCHIVE_REASONS.len()),
                "pick",
            ),
            ("enter", "archive"),
            ("esc", "cancel"),
        ]),
        Mode::EditChoice(_) => hint(&[("p/c/t", "pick"), ("esc", "back to the task")]),
        Mode::EscalationReason { .. } => hint(&[
            (
                &format!("j/k 1-{}", crate::model::ESCALATION_REASONS.len()),
                "pick",
            ),
            ("enter", "correct the reason"),
            ("esc", "cancel"),
        ]),
        Mode::ConfirmJiraUnlink(_) => hint(&[("y", "unlink"), ("n", "cancel")]),
        Mode::EnginePicker { .. } => hint(&[("j/k", "move"), ("enter", "set"), ("esc", "back")]),
        Mode::ClonePrompt { .. } => hint(&[
            ("type", "filter folders"),
            ("↑/↓", "move"),
            ("enter", "clone here"),
            ("esc", "stay read-only"),
        ]),
        Mode::PrRepoFilter { .. } => hint(&[
            ("type", "filter repos"),
            ("↑/↓", "move"),
            ("enter", "set the filter"),
            ("esc", "cancel"),
        ]),
        Mode::SlackPick { .. } | Mode::CompliancePick { .. } => {
            hint(&[("j/k", "pick"), ("enter", "save"), ("esc", "cancel")])
        }
        Mode::SlackSnooze { .. } => {
            hint(&[("j/k 1-4", "pick"), ("enter", "snooze"), ("esc", "cancel")])
        }
        Mode::SlackDismiss { .. } => hint(&[
            ("n", "no reply needed"),
            ("b", "bad draft"),
            ("s", "skip"),
            ("esc", "cancel"),
        ]),
        Mode::SlackTask { .. } => hint(&[("y", "create the ticket"), ("n", "cancel")]),
        Mode::SlackWatchAdd { .. } => hint(&[
            ("type", "@handle, #channel or a word"),
            ("↑/↓", "pick"),
            ("enter", "watch"),
            ("esc", "cancel"),
        ]),
        Mode::ConfirmApproveAll(_) => hint(&[("y", "approve them all"), ("n", "cancel")]),
        Mode::ConfirmMany { .. } => hint(&[("y", "do it to all of them"), ("n", "cancel")]),
        Mode::ConfirmApproveMany { .. } => hint(&[("y", "approve them"), ("n", "cancel")]),
        Mode::ConfirmBase { .. } => hint(&[("y", "approve the base image"), ("n/esc", "cancel")]),
        Mode::ConfirmMask { .. } => hint(&[("y", "approve the tool mask"), ("n/esc", "cancel")]),
        Mode::Command { text, .. } => Line::from(vec![
            Span::from(" :").fg(c(ACCENT)).bold(),
            Span::from(format!("{text}▏")),
            Span::from("   tab completes · enter runs · esc closes").fg(c(SUBTEXT0)),
        ]),
        Mode::Help { .. } => scope_footer(app, Scope::Help),
        // The views, the ticket popup and the Watches popup: a few short words, as before the
        // key registry. The sheet behind `?` lists the rest.
        _ => view_footer(app, width),
    }
}

fn view_footer(app: &App, width: u16) -> Line<'static> {
    match keys::active_scope(app) {
        Scope::Detail => detail_footer(app, width),
        scope => fitted_footer(&keys::view_footer(app, scope), &[("?", "all keys")], width),
    }
}

/// The task view's footer: the keys that work on this card now, in priority order (`keys::detail_footer`),
/// as many as fit `width`, then `? all keys` and `esc back`. The actions the decision bar offers are
/// repeated here, so a key the bar had no room for is still on screen; nothing else is listed that
/// does not work (an edit on a running card, a send back at no gate).
fn detail_footer(app: &App, width: u16) -> Line<'static> {
    fitted_footer(
        &keys::detail_footer(app),
        &[("?", "all keys"), ("esc", "back")],
        width,
    )
}

/// A footer fitted to `width`: `keys` in priority order while they fit beside `tail`, whole hints only,
/// then `tail`. On a terminal too narrow for the tail, its first hint alone.
fn fitted_footer(keys: &[(String, String)], tail: &[(&str, &str)], width: u16) -> Line<'static> {
    let seg = |key: &str, desc: &str| {
        vec![
            Span::from(format!(" {key} ")).fg(c(BASE)).bg(c(ACCENT)),
            Span::from(format!(" {desc}  ")).fg(c(SUBTEXT0)),
        ]
    };
    let tail_spans: Vec<Span<'static>> = tail.iter().flat_map(|(k, d)| seg(k, d)).collect();
    let room = (width as usize).saturating_sub(1);
    let mut spans = vec![Span::raw(" ")];
    let mut used = 0;
    let tail_w: usize = tail_spans.iter().map(Span::width).sum();
    for (key, desc) in keys {
        let one = seg(key, desc);
        let w: usize = one.iter().map(Span::width).sum();
        if used + w + tail_w > room {
            break;
        }
        used += w;
        spans.extend(one);
    }
    // The tail keeps its place when it fits; on a terminal too narrow for it, `?` alone.
    if used + tail_w <= room {
        spans.extend(tail_spans);
    } else if let Some((k, d)) = tail.first() {
        spans.extend(seg(k, d));
    }
    Line::from(spans)
}

/// How many keys the footer shows: `?` and seven more fit in 120 columns with these labels.
const FOOTER_KEYS: usize = 8;

/// The footer of a scope: its `On` bindings by weight, `?` first.
fn scope_footer(app: &App, scope: Scope) -> Line<'static> {
    let keys: Vec<(String, String)> = keys::footer_keys(app, scope, FOOTER_KEYS)
        .into_iter()
        .map(|b| (b.short_keys(), b.label.to_string()))
        .collect();
    hint_owned(&keys)
}

/// The which-key strip: ` g ▸  g first ticket   s order by stage …   esc `.
fn which_key_line(prefix: char, seconds: &[(char, &str)]) -> Line<'static> {
    let mut spans = vec![
        Span::from(format!(" {prefix} ▸ "))
            .fg(c(BASE))
            .bg(c(ACCENT))
            .bold(),
    ];
    for (key, label) in seconds {
        spans.push(Span::from(format!("  {key} ")).fg(c(ACCENT)).bold());
        spans.push(Span::from((*label).to_string()).fg(c(SUBTEXT0)));
    }
    spans.push(Span::from("   esc").fg(c(SUBTEXT0)));
    Line::from(spans)
}

fn hint_owned(keys: &[(String, String)]) -> Line<'static> {
    let mut spans = vec![Span::raw(" ")];
    for (key, desc) in keys {
        spans.push(Span::from(format!(" {key} ")).fg(c(BASE)).bg(c(ACCENT)));
        spans.push(Span::from(format!(" {desc}  ")).fg(c(SUBTEXT0)));
    }
    Line::from(spans)
}

fn hint(keys: &[(&str, &str)]) -> Line<'static> {
    let mut spans = vec![Span::raw(" ")];
    for (key, desc) in keys {
        spans.push(Span::from(format!(" {key} ")).fg(c(BASE)).bg(c(ACCENT)));
        spans.push(Span::from(format!(" {desc}  ")).fg(c(SUBTEXT0)));
    }
    Line::from(spans)
}

/// One drawn column: its width and whether its cards show or only its header bar.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Slot {
    pub column: usize,
    pub width: u16,
    pub full: bool,
}

/// Which columns the board draws at a width, and how wide. The columns not in `slots` are hidden.
#[derive(Debug)]
pub(crate) struct BoardLayout {
    pub slots: Vec<Slot>,
}

impl BoardLayout {
    pub fn hidden(&self) -> Vec<usize> {
        (0..COLUMNS.len())
            .filter(|c| !self.slots.iter().any(|s| s.column == *c))
            .collect()
    }
}

/// Fits the eight columns to `width`. All eight at `MIN_COLUMN_WIDTH` or more when they fit, sharing
/// the width up to `MAX_COLUMN_WIDTH`. When they do not: Done narrows to its header first, then the
/// empty columns (farthest from the cursor first), and only then do columns drop. A drop takes the
/// farthest column from the cursor, but one with a card that needs the person goes last: those stay in
/// view as long as anything else can go. The focused column is never narrowed by the width and never
/// dropped. A column folded by hand (`zc`) stays narrow.
pub(crate) fn board_layout(app: &App, width: u16) -> BoardLayout {
    let n = COLUMNS.len();
    let focus = app.focus.min(n - 1);
    let needs: Vec<bool> = (0..n)
        .map(|c| {
            app.indices(c)
                .iter()
                .any(|&i| app.tasks[i].look().needs_person())
        })
        .collect();
    let empty: Vec<bool> = (0..n).map(|c| app.indices(c).is_empty()).collect();
    let mut full: Vec<bool> = (0..n).map(|c| !app.folded.contains(&c)).collect();
    let mut shown = vec![true; n];
    let fits = |full: &[bool], shown: &[bool]| -> bool {
        let used: u32 = (0..n)
            .filter(|&c| shown[c])
            .map(|c| {
                u32::from(if full[c] {
                    MIN_COLUMN_WIDTH
                } else {
                    FOLD_WIDTH
                })
            })
            .sum();
        used <= u32::from(width)
    };

    if let Some(done) = COLUMNS.iter().position(|c| *c == "Done")
        && !fits(&full, &shown)
        && done != focus
        && !needs[done]
    {
        full[done] = false;
    }
    // Farthest from the cursor first; on a tie the right-hand column goes first.
    let mut by_distance: Vec<usize> = (0..n).collect();
    by_distance.sort_by_key(|&c| (std::cmp::Reverse(c.abs_diff(focus)), std::cmp::Reverse(c)));
    for &c in &by_distance {
        if !fits(&full, &shown) && c != focus && full[c] && empty[c] {
            full[c] = false;
        }
    }
    for pass in [false, true] {
        for &c in &by_distance {
            if !fits(&full, &shown) && c != focus && shown[c] && needs[c] == pass {
                shown[c] = false;
            }
        }
    }
    let shown: Vec<usize> = (0..n).filter(|&c| shown[c]).collect();
    let narrow = shown.iter().filter(|&&c| !full[c]).count() as u16 * FOLD_WIDTH;
    let wide = shown.iter().filter(|&&c| full[c]).count() as u16;
    let room = width.saturating_sub(narrow);
    let even = room.checked_div(wide).unwrap_or(0);
    // Past the cap the rest is margin; under it, an uneven width goes one cell at a time to the first columns.
    let (share, extra) = (
        even.min(MAX_COLUMN_WIDTH),
        if even < MAX_COLUMN_WIDTH {
            room.checked_rem(wide).unwrap_or(0)
        } else {
            0
        },
    );
    let mut given = 0;
    let slots = shown
        .into_iter()
        .map(|column| {
            if full[column] {
                given += 1;
                Slot {
                    column,
                    width: share + u16::from(given <= extra),
                    full: true,
                }
            } else {
                Slot {
                    column,
                    width: FOLD_WIDTH,
                    full: false,
                }
            }
        })
        .collect();
    BoardLayout { slots }
}

/// The header's right side when a column is not fully shown: `→ Ship 1 ⏸ · Done 12`. Each column that is
/// hidden or collapsed with how many of its cards need you, else how many it holds. The arrow points to
/// where they are, from the cursor.
pub(crate) fn board_note(app: &App, width: u16) -> Option<Line<'static>> {
    let layout = board_layout(app, width);
    let mut aside: Vec<usize> = layout.hidden();
    aside.extend(layout.slots.iter().filter(|s| !s.full).map(|s| s.column));
    aside.sort_unstable();
    if aside.is_empty() {
        return None;
    }
    let arrow = match (
        aside.iter().any(|&c| c < app.focus),
        aside.iter().any(|&c| c > app.focus),
    ) {
        (true, true) => "↔",
        (true, false) => "←",
        _ => "→",
    };
    let mut spans = vec![Span::styled(format!("{arrow} "), theme::label())];
    for (i, column) in aside.into_iter().enumerate() {
        let indices = app.indices(column);
        let need = indices
            .iter()
            .filter(|&&j| app.tasks[j].look().needs_person())
            .count();
        spans.push(Span::styled(
            format!("{}{} ", if i == 0 { "" } else { "· " }, COLUMNS[column]),
            theme::label(),
        ));
        spans.push(if need > 0 {
            Span::styled(
                format!("{need} {}", look_glyph(Look::NeedsYou)),
                theme::needs_you().bold(),
            )
        } else {
            Span::styled(indices.len().to_string(), theme::label())
        });
        spans.push(Span::raw(" "));
    }
    spans.pop();
    Some(Line::from(spans))
}

/// Cells a card's lines get inside a column `area_width` wide: the border, the padding and the gutter go.
fn card_width(area_width: u16) -> usize {
    usize::from(area_width.saturating_sub(6))
}

fn render_board(frame: &mut Frame, area: Rect, app: &App) {
    if app.fold {
        render_board_folded(frame, area, app);
        return;
    }
    let layout = board_layout(app, area.width);
    let rects =
        Layout::horizontal(layout.slots.iter().map(|s| Constraint::Length(s.width))).split(area);

    app.column_rects.borrow_mut().clear();
    for (slot, rect) in layout.slots.iter().zip(rects.iter()) {
        app.column_rects.borrow_mut().push((slot.column, *rect));
        render_column(frame, *rect, app, slot.column, slot.full);
    }
}

/// Which card a click `row` lines below a column's top border lands on, counting each card's own
/// height (as drawn: marked, new, by density) and the repo separators, from the first item the list
/// scrolled to in the last frame.
pub(crate) fn card_at_row(app: &App, column: usize, area_width: u16, row: usize) -> usize {
    let width = card_width(area_width);
    let indices = app.indices(column);
    let by_repo = app.group == GroupBy::Repo;
    let offset = app.list_offsets.borrow().get(column).copied().unwrap_or(0);
    let mut item = 0;
    let mut top = 0;
    let mut last_repo: Option<Option<&str>> = None;
    for (position, &i) in indices.iter().enumerate() {
        let task = &app.tasks[i];
        if by_repo && last_repo != Some(task.repo_name()) {
            if item >= offset {
                top += 1;
            }
            item += 1;
            last_repo = Some(task.repo_name());
        }
        if item >= offset {
            top += board_card_lines(app, task, None, width).len();
        }
        item += 1;
        if row < top {
            return position;
        }
    }
    indices.len().saturating_sub(1)
}

/// A card's lines as the board draws them, for the renderer and for hit-testing alike.
fn board_card_lines(
    app: &App,
    task: &Task,
    spend_p90: Option<f64>,
    width: usize,
) -> Vec<Line<'static>> {
    card_lines_noted(
        task,
        spend_p90,
        app.marked.contains(&task.id),
        app.is_new(task),
        app.density,
        width,
        app.stop_note(task).as_deref(),
    )
}

/// Every column at once: the focused one expanded, the rest collapsed to their header bar.
/// Lets a narrow terminal keep every column's presence and count in view, instead of scrolling
/// columns off-screen entirely.
fn render_board_folded(frame: &mut Frame, area: Rect, app: &App) {
    let constraints: Vec<Constraint> = (0..COLUMNS.len())
        .map(|column| {
            if column == app.focus {
                Constraint::Fill(1)
            } else {
                Constraint::Length(FOLD_WIDTH)
            }
        })
        .collect();
    let rects = Layout::horizontal(constraints).split(area);

    app.column_rects.borrow_mut().clear();
    for (column, rect) in rects.iter().enumerate() {
        app.column_rects.borrow_mut().push((column, *rect));
        render_column(frame, *rect, app, column, column == app.focus);
    }
}

fn render_column(frame: &mut Frame, area: Rect, app: &App, column: usize, expanded: bool) {
    let focused = column == app.focus;
    let indices = app.indices(column);

    let mut title = vec![
        Span::from(format!(" {} ", COLUMNS[column])).bold(),
        Span::from(format!("{} ", indices.len())).fg(c(SUBTEXT0)),
    ];
    if expanded {
        for look in [
            Look::Escalated,
            Look::NeedsYou,
            Look::Working,
            Look::Queued,
            Look::Paused,
        ] {
            let count = indices
                .iter()
                .filter(|&&i| app.tasks[i].look() == look)
                .count();
            if count > 0 {
                title
                    .push(Span::from(format!("{}{count} ", look_glyph(look))).fg(look_color(look)));
            }
        }
    } else {
        // Collapsed: the count, and what needs you, so a card waiting on the person is never only a number.
        let need = indices
            .iter()
            .filter(|&&i| app.tasks[i].look().needs_person())
            .count();
        if need > 0 {
            title.push(Span::styled(
                format!("{}{need} ", look_glyph(Look::NeedsYou)),
                theme::needs_you(),
            ));
        }
    }

    let border = if focused { ACCENT } else { MUTED };
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(border)))
        .padding(Padding::horizontal(1))
        .title(Line::from(title));

    if !expanded {
        // Folded: just the header bar (title and counts), no room to show cards legibly.
        frame.render_widget(block, area);
        return;
    }

    let p90 = spend_p90(&app.tasks);
    // Two cells go to the highlight symbol, one to the padding each side.
    let width = card_width(area.width);
    let by_repo = app.group == GroupBy::Repo;
    let mut items: Vec<ListItem> = Vec::new();
    let mut positions = Vec::with_capacity(indices.len());
    let mut last_repo: Option<Option<&str>> = None;
    for &i in &indices {
        let task = &app.tasks[i];
        if by_repo && last_repo != Some(task.repo_name()) {
            let count = indices
                .iter()
                .filter(|&&j| app.tasks[j].repo_name() == task.repo_name())
                .count();
            items.push(repo_separator(task.repo_name(), count, width));
            last_repo = Some(task.repo_name());
        }
        positions.push(items.len());
        items.push(ListItem::new(board_card_lines(app, task, p90, width)));
    }
    let list = List::new(items)
        .block(block)
        .highlight_style(selection_style())
        .highlight_symbol("› ");

    let mut state = ListState::default();
    if focused && !indices.is_empty() {
        state.select(
            positions
                .get(app.selection[column])
                .copied()
                .or(positions.last().copied()),
        );
    }
    frame.render_stateful_widget(list, area, &mut state);
    let mut offsets = app.list_offsets.borrow_mut();
    if offsets.len() <= column {
        offsets.resize(column + 1, 0);
    }
    offsets[column] = state.offset();
}

/// Under `gr` ordering: `── luna-tui 3 ─────`, a line that names the group the cards below
/// belong to, in the repo's colour.
fn repo_separator(repo: Option<&str>, count: usize, width: usize) -> ListItem<'static> {
    let name = repo.map_or("no repo".to_string(), |r| crate::model::plain(r, 60));
    let colour = repo.map_or(SUBTEXT0, |r| REPO_COLOURS[repo_colour_slot(r)]);
    let head = format!("── {name} {count} ");
    let rule = "─".repeat(width.saturating_sub(head.chars().count()));
    ListItem::new(Line::from(
        Span::from(format!("{head}{rule}")).fg(c(colour)),
    ))
}

/// A board card. One colour per repo, so a column scans by repo: the bar and the name share it.
const REPO_COLOURS: [Color; REPO_COLOUR_SLOTS] = [BLUE, GREEN, PEACH, LAVENDER, YELLOW, RED];

/// What leads a card's first line: the marks, a repo-coloured bar, the issue number. The title
/// follows, so a narrow column cuts the identifiers, never the words. A ticket past one of its SLA
/// clocks leads with `‼` and goes red, like an overdue Slack row.
fn card_prefix(task: &Task, marked: bool, is_new: bool) -> Vec<Span<'static>> {
    let mut spans = Vec::new();
    if marked {
        spans.push(Span::from("◆ ").fg(c(ACCENT)).bold());
    }
    if is_new {
        spans.push(Span::from("• ").fg(c(YELLOW)).bold());
    }
    if let Some(repo) = task.repo_name() {
        spans.push(Span::from("▌").fg(c(REPO_COLOURS[repo_colour_slot(repo)])));
    }
    if task.overdue() {
        spans.push(Span::from("‼ ").fg(c(RED)).bold());
    }
    if task.route == "setup" {
        spans.push(Span::from("⚙ ").fg(c(SUBTEXT0)));
    }
    spans.push(Span::from(task.issue_prefix()).fg(c(SUBTEXT0)));
    spans
}

/// A title in at most two lines: the first `first` cells wide (the prefix took the rest of the row),
/// the second `rest` wide, ending in `…` when the title does not fit. A title that fits is one line.
fn title_lines(title: &str, first: usize, rest: usize) -> Vec<String> {
    let first = first.max(4);
    let rest = rest.max(4);
    let head = text::wrap(title, first, 0)
        .into_iter()
        .next()
        .unwrap_or_default();
    let taken = head.split_whitespace().count();
    let words: Vec<&str> = title.split_whitespace().collect();
    // A single word wider than the line wraps mid-word: cut it with an ellipsis instead.
    if head.split_whitespace().collect::<Vec<_>>() != words[..taken.min(words.len())]
        || cells(&head) > first
    {
        return vec![text::ellipsis(title, first)];
    }
    let remainder = words[taken..].join(" ");
    if remainder.is_empty() {
        return vec![head];
    }
    let mut second = text::wrap(&remainder, rest, 0);
    if second.len() > 1 || second.first().is_some_and(|l| cells(l) > rest) {
        return vec![head, text::ellipsis(&remainder, rest)];
    }
    vec![head, second.remove(0)]
}

/// `spans` cut to `width` cells: the span that crosses the edge ends in `…`, the ones after it go.
fn fit_spans(spans: Vec<Span<'static>>, width: usize) -> Line<'static> {
    let mut out = Vec::with_capacity(spans.len());
    let mut used = 0;
    for span in spans {
        let w = span.width();
        if used + w <= width {
            used += w;
            out.push(span);
            continue;
        }
        let room = width.saturating_sub(used);
        out.push(Span::styled(
            text::ellipsis(&span.content, room),
            span.style,
        ));
        break;
    }
    Line::from(out)
}

/// The card's lines by density: the title (two lines when it needs them, ending in `…` when it
/// needs more); `#id · repo`; the status with its age and badges; and, when comfortable, the worked /
/// diff / tests line. Every line fits `width`, cut with `…`. Compact is the title alone with the
/// status glyph and the age.
#[cfg(test)]
fn card_lines(
    task: &Task,
    spend_p90: Option<f64>,
    marked: bool,
    is_new: bool,
    density: Density,
    width: usize,
) -> Vec<Line<'static>> {
    card_lines_noted(task, spend_p90, marked, is_new, density, width, None)
}

/// `card_lines`, with a stopped card's note (`acts in 3:12`, `waiting for you`) after its status.
fn card_lines_noted(
    task: &Task,
    spend_p90: Option<f64>,
    marked: bool,
    is_new: bool,
    density: Density,
    width: usize,
    note: Option<&str>,
) -> Vec<Line<'static>> {
    let look = task.look();
    let age = age(&task.updated_at, now_secs());
    // Red once a clock is past; yellow while the running stage is past 80% of its target.
    let age_colour = if task.overdue() {
        RED
    } else if task.stage_warn() {
        YELLOW
    } else {
        SUBTEXT0
    };
    let title = crate::model::plain(&task.title, 400);
    if density == Density::Compact {
        let mut spans = Vec::new();
        if marked {
            spans.push(Span::from("◆ ").fg(c(ACCENT)).bold());
        }
        if is_new {
            spans.push(Span::from("• ").fg(c(YELLOW)).bold());
        }
        if task.overdue() {
            spans.push(Span::from("‼ ").fg(c(RED)).bold());
        }
        spans.push(Span::from(format!("{} ", look_glyph(look))).fg(look_color(look)));
        let used: usize = spans.iter().map(Span::width).sum::<usize>() + cells(&age) + 1;
        let title = Span::from(text::ellipsis(&title, width.saturating_sub(used).max(4))).bold();
        spans.push(if task.overdue() {
            title.fg(c(RED))
        } else {
            title
        });
        spans.push(Span::from(format!(" {age}")).fg(c(age_colour)));
        return vec![Line::from(spans)];
    }

    let mut lines = Vec::new();
    let mut head = card_prefix(task, marked, is_new);
    let prefix: usize = head.iter().map(Span::width).sum();
    let mut parts = title_lines(
        &title,
        width.saturating_sub(prefix),
        width.saturating_sub(1),
    )
    .into_iter();
    let bold = |text: String| {
        let span = Span::from(text).bold();
        if task.overdue() {
            span.fg(c(RED))
        } else {
            span
        }
    };
    head.push(bold(parts.next().unwrap_or_default()));
    lines.push(fit_spans(head, width));
    for part in parts {
        lines.push(Line::from(vec![Span::raw(" "), bold(part)]));
    }

    let mut ids = format!("  #{}", task.short_id());
    if let Some(repo) = task.repo_name() {
        ids.push_str(&format!(" · {}", crate::model::plain(repo, 60)));
    }
    if let Some(number) = task.source.as_ref().and_then(|s| s.number) {
        ids.push_str(&format!(" · gh#{number}"));
    }
    if let Some(key) = task.jira_key() {
        ids.push_str(&format!(" · {key}"));
    }
    if let Some(part) = &task.split_part {
        ids.push_str(&format!(" · part {}/{}", part.n, part.of));
    }
    lines.push(Line::from(
        Span::from(text::ellipsis(&ids, width)).fg(c(SUBTEXT0)),
    ));

    let mut badges: Vec<Span<'static>> = Vec::new();
    if task.worktree_path.is_some() {
        badges.push(Span::from(" ⎇").fg(c(ACCENT)));
    }
    if task.retries.total > 1 {
        badges.push(Span::from(format!(" ×{}", task.retries.total)).fg(c(PEACH)));
    }
    if task.repo_path.is_none() && task.state == "draft" {
        badges.push(Span::from(" no repo").fg(c(SUBTEXT0)));
    }
    // A dim `$` on the tickets above the p90 of spend: the expensive ones at a glance.
    if task
        .spent_usd
        .zip(spend_p90)
        .is_some_and(|(spent, p90)| spent > p90)
    {
        badges.push(Span::from(" $").fg(c(SUBTEXT0)));
    }
    // The status and its age come first: a status too long for the card ends in `…`, and a badge that does not fit is left out.
    let age_part = format!(" · {age}");
    let label = format!("{} {}", look_glyph(look), task.status_label());
    let room = width.saturating_sub(2 + text::cells(&age_part));
    let status = if room >= 8 {
        text::ellipsis(&label, room)
    } else {
        label
    };
    let mut used = 2 + text::cells(&status) + text::cells(&age_part);
    let mut meta = vec![
        Span::raw("  "),
        Span::from(status).fg(look_color(look)).bold(),
        Span::from(age_part).fg(c(age_colour)),
    ];
    for badge in badges {
        if used + badge.width() <= width {
            used += badge.width();
            meta.push(badge);
        }
    }
    lines.push(fit_spans(meta, width));
    // A stopped card says on its own line when the machine acts on it, or that it waits for a person.
    if let Some(note) = note {
        let style = if note.starts_with("acts") {
            theme::working()
        } else {
            theme::needs_you()
        };
        lines.push(Line::from(Span::styled(
            text::ellipsis(&format!("  {note}"), width),
            style,
        )));
    }
    if density == Density::Comfortable {
        lines.push(task.triad().map_or_else(Line::default, |t| {
            Line::from(Span::from(text::ellipsis(&format!("  {t}"), width)).fg(c(SUBTEXT0)))
        }));
    }
    lines
}

pub(crate) fn bullets(items: &[String]) -> Vec<Line<'static>> {
    items
        .iter()
        .map(|item| Line::from(format!("  • {}", detail::plain(item))))
        .collect()
}

pub(crate) fn json_list(value: &Value) -> Vec<String> {
    value
        .as_array()
        .map(|items| {
            items
                .iter()
                .filter_map(|i| i.as_str().map(detail::plain))
                .collect()
        })
        .unwrap_or_default()
}

/// The approve prompt's hint at a stop with a suggestion: what an empty answer does.
fn enter_alone(app: &App, id: &str) -> Option<String> {
    app.loaded_suggestion(id)
        .map(|s| format!("enter alone: {}", text::ellipsis(&s, 60)))
}

/// The reason prompt's hint at a gate that takes a structured note, if it does.
pub(crate) fn reason_placeholder(state: &str) -> Option<&'static str> {
    (state == "awaiting_ship").then_some("what to change (t=12.5 scene=<id> el=<id> …)")
}

/// `text` wrapped at word boundaries to `width` columns.
fn wrap_words(text: &str, width: usize) -> Vec<String> {
    let mut lines: Vec<String> = Vec::new();
    for word in text.split_whitespace() {
        match lines.last_mut() {
            Some(last) if last.chars().count() + 1 + word.chars().count() <= width => {
                last.push(' ');
                last.push_str(word);
            }
            _ => lines.push(word.to_string()),
        }
    }
    lines
}

/// The Evidence Pack from `requested.evidence`: its format (and why it degraded), the summary's first
/// three lines, the verdict and artifact count and up to three paths as before, a line per scenario,
/// up to six media, and for a video the critic's verdict, mean score and first two defects.
pub(crate) fn evidence_lines(value: &Value) -> Vec<String> {
    let Some(verdict) = value["verdict"].as_str() else {
        return Vec::new();
    };
    let count = value["artifactCount"].as_u64().unwrap_or(0);
    let mut lines = Vec::new();
    if let Some(format) = value["format"].as_str() {
        lines.push(match value["note"].as_str() {
            Some(note) => format!("format: {format} (degraded: {note})"),
            None => format!("format: {format}"),
        });
    }
    if let Some(summary) = value["summary"].as_str() {
        lines.extend(wrap_words(summary, 76).into_iter().take(3));
    }
    lines.push(format!("verdict: {verdict}"));
    lines.push(format!(
        "{count} artifact{}",
        if count == 1 { "" } else { "s" }
    ));
    lines.extend(json_list(&value["thumbnails"]).into_iter().take(3));
    for row in value["scenarios"].as_array().into_iter().flatten() {
        let Some(text) = row["text"].as_str() else {
            continue;
        };
        let mark = match row["result"].as_str() {
            Some("pass") => "✓",
            Some("fail") => "✗",
            Some("partial") => "~",
            _ => "?",
        };
        lines.push(format!("{mark} {text}"));
    }
    for media in value["media"].as_array().into_iter().flatten().take(6) {
        if let (Some(label), Some(url)) = (media["label"].as_str(), media["url"].as_str()) {
            lines.push(format!("media: {label}  {url}"));
        }
    }
    let video = &value["video"];
    if let Some(critic) = video["verdict"].as_str() {
        let scores: Vec<f64> = video["scores"]
            .as_object()
            .map(|m| m.values().filter_map(Value::as_f64).collect())
            .unwrap_or_default();
        let defects = video["defects"].as_array().cloned().unwrap_or_default();
        let mean = if scores.is_empty() {
            String::new()
        } else {
            format!(
                " · {:.1}/10",
                scores.iter().sum::<f64>() / scores.len() as f64
            )
        };
        lines.push(format!(
            "critic: {critic}{mean} · {} defect{}",
            defects.len(),
            if defects.len() == 1 { "" } else { "s" }
        ));
        for d in defects.iter().take(2) {
            let scene = d["scene"]
                .as_str()
                .map(|s| format!(" {s}"))
                .unwrap_or_default();
            lines.push(format!(
                "{} @{:.1}{scene}: {}",
                d["priority"].as_str().unwrap_or("P?"),
                d["t"].as_f64().unwrap_or(0.0),
                d["symptom"].as_str().unwrap_or("")
            ));
        }
    }
    lines
}

/// The card's own Evidence Pack as the board shows it with no gate open: format and why it was degraded, the summary, results, scenarios, media (a web link, never a
/// local path), the film's verdict and whether the pack is published. Every text is made plain.
pub(crate) fn pack_lines(value: &Value) -> Vec<String> {
    use crate::detail::plain;
    let mut lines = Vec::new();
    if let Some(format) = value["format"].as_str() {
        lines.push(match value["note"].as_str() {
            Some(note) => format!("format: {} (degraded: {})", plain(format), plain(note)),
            None => format!("format: {}", plain(format)),
        });
    }
    if let Some(summary) = value["summary"].as_str() {
        lines.extend(wrap_words(&plain(summary), 76).into_iter().take(3));
    }
    let results = &value["results"];
    if results.is_object() {
        let layer = |v: &Value| match (v["passed"].as_u64(), v["total"].as_u64()) {
            (Some(p), Some(t)) => format!("{p}/{t}"),
            _ => "none".to_string(),
        };
        lines.push(format!(
            "results: unit {} · integration {} · e2e {}",
            layer(&results["unit"]),
            layer(&results["integration"]),
            layer(&results["e2e"])
        ));
    }
    for row in value["scenarios"].as_array().into_iter().flatten() {
        let Some(text) = row["text"].as_str() else {
            continue;
        };
        let mark = match row["result"].as_str() {
            Some("pass") => "✓",
            Some("fail") => "✗",
            Some("partial") => "~",
            _ => "?",
        };
        lines.push(format!("{mark} {}", plain(text)));
    }
    // The publish result the machine stamped on the pack; a pack from before that field is read from its links.
    let published = value["published"].as_bool().unwrap_or_else(|| {
        value["media"]
            .as_array()
            .into_iter()
            .flatten()
            .any(|m| m["url"].as_str().unwrap_or("").starts_with("https://"))
    });
    for media in value["media"].as_array().into_iter().flatten().take(6) {
        let Some(label) = media["label"].as_str() else {
            continue;
        };
        match media["url"].as_str() {
            Some(url) if url.starts_with("https://") => {
                lines.push(format!("media: {}  {}", plain(label), plain(url)))
            }
            _ => lines.push(format!("media: {} (local copy)", plain(label))),
        }
    }
    if let Some(critic) = value["video"]["verdict"].as_str() {
        let scores: Vec<f64> = value["video"]["scores"]
            .as_object()
            .map(|m| m.values().filter_map(Value::as_f64).collect())
            .unwrap_or_default();
        let mean = if scores.is_empty() {
            String::new()
        } else {
            format!(
                " · {:.1}/10",
                scores.iter().sum::<f64>() / scores.len() as f64
            )
        };
        lines.push(format!("critic: {}{mean}", plain(critic)));
    }
    lines.push(format!(
        "published: {}",
        if published { "yes" } else { "no" }
    ));
    lines
}

/// Counts, calibration and the proposed rules text from `requested.rules`, at most 12 lines of
/// it, each cut to `width` columns. Empty when the review proposed nothing.
pub(crate) fn rules_lines(value: &Value, width: usize) -> Vec<String> {
    // The rules text is a model's: every control character, an escape sequence included, becomes a space.
    let markdown = detail::plain(value["markdown"].as_str().unwrap_or(""));
    let recalibration = value["recalibration"].as_array().map_or(0, Vec::len);
    let updates = value["promptUpdates"].as_array().map_or(0, Vec::len);
    let promotions: Vec<String> = value["factPromotions"]
        .as_array()
        .map(|a| {
            a.iter()
                .map(|p| {
                    format!(
                        "promote to {}: {}",
                        crate::detail::plain(p["section"].as_str().unwrap_or(""))
                            .replace('\n', " "),
                        crate::detail::plain(p["text"].as_str().unwrap_or("")).replace('\n', " ")
                    )
                })
                .collect()
        })
        .unwrap_or_default();
    if markdown.trim().is_empty() && recalibration == 0 && updates == 0 && promotions.is_empty() {
        return Vec::new();
    }
    const MAX: usize = 12;
    let mut counts = format!(
        "{} incident(s) · {} pattern(s)",
        value["incidents"].as_u64().unwrap_or(0),
        value["patterns"].as_u64().unwrap_or(0)
    );
    if let Some(bias) = value["calibration"]["estLocBias"].as_f64() {
        counts.push_str(&format!(" · estLocBias {bias}"));
    }
    let text: Vec<&str> = markdown.lines().filter(|l| !l.trim().is_empty()).collect();
    let mut lines = vec![counts];
    if recalibration > 0 || updates > 0 {
        lines.push(format!(
            "recalibration: {recalibration} · prompt updates: {updates}"
        ));
    }
    lines.extend(
        promotions
            .iter()
            .map(|l| l.chars().take(width).collect::<String>()),
    );
    lines.extend(
        text.iter()
            .take(MAX)
            .map(|l| l.chars().take(width).collect::<String>()),
    );
    if text.len() > MAX {
        lines.push(format!("… +{} more", text.len() - MAX));
    }
    lines
}

/// One line per proved check: `✓ name: cmd` or `✗ name: cmd`, a failed one followed by the
/// last lines of its output.
pub(crate) fn proof_lines(value: &Value) -> Vec<(bool, String)> {
    const TAIL: usize = 3;
    let Some(items) = value.as_array() else {
        return Vec::new();
    };
    let mut lines = Vec::new();
    for item in items {
        let ok = item["ok"].as_bool().unwrap_or(false);
        let name = detail::plain(item["name"].as_str().unwrap_or("check"));
        let cmd = detail::plain(item["cmd"].as_str().unwrap_or(""));
        lines.push((ok, format!("{} {name}: {cmd}", if ok { "✓" } else { "✗" })));
        if !ok && let Some(tail) = item["tail"].as_str() {
            let shown: Vec<&str> = tail.lines().filter(|l| !l.trim().is_empty()).collect();
            for line in shown.iter().rev().take(TAIL).rev() {
                lines.push((ok, format!("    {}", detail::plain(line))));
            }
        }
    }
    lines
}

/// Where a paused or escalated ticket picks up; an escalated one also says how to retry it.
pub(crate) fn continues_line(state: &str, stage: &str) -> String {
    if state == "escalated" {
        format!("Continues at: {stage} · a retries it (add guidance if you like)")
    } else {
        format!("Continues at: {stage}")
    }
}

/// One activity entry in words.
pub(crate) fn describe(event: &TaskEvent) -> String {
    let p = &event.payload;
    let s = |key: &str| p[key].as_str().unwrap_or("?").to_string();
    let time = event.at.get(11..19).unwrap_or("");
    let what = match event.kind.as_str() {
        "transition" => format!("{} → {}", s("from"), s("to")),
        "stage.started" => format!("▶ {} #{}", s("stage"), p["attempt"]),
        "stage.finished" => {
            let error = p["error"]
                .as_str()
                .or_else(|| p["detail"]["error"].as_str())
                .map(|e| format!(": {e}"))
                .unwrap_or_default();
            format!("■ {} #{} {}{error}", s("stage"), p["attempt"], s("status"))
        }
        "task.created" => "created".to_string(),
        "gate.auto_answered" => crate::gate::event_answer(p),
        "stage.retry" => match p["cause"].as_str() {
            Some(cause) => format!("retry #{}: {}", p["attempt"], detail::plain(cause)),
            None => format!("retry #{}", p["attempt"]),
        },
        "task.edited" => "edited".to_string(),
        "stage.note" => format!("{}: {}", s("stage"), s("note")),
        "loop.crashed" => format!("stage loop stopped: {}", s("error")),
        "jira.transitioned" => format!("jira → {}", s("to")),
        "jira.blocked" => {
            let why = p["why"]
                .as_str()
                .map(|w| format!(" — {w}"))
                .unwrap_or_default();
            format!(
                "jira blocked: no transition to \"{}\" from \"{}\"{why}",
                s("wanted"),
                s("current")
            )
        }
        "jira.moved" => format!("jira moved to {}", s("status")),
        "sandbox.egress_blocked" => match p["more"].as_u64() {
            Some(more) => format!("blocked: {more} more ({})", detail::plain(&s("step"))),
            None => {
                let count = p["count"]
                    .as_u64()
                    .filter(|c| *c > 1)
                    .map(|c| format!(" x{c}"))
                    .unwrap_or_default();
                format!(
                    "blocked: {}:{} ({}, {}){count}",
                    detail::plain(&s("host")),
                    p["port"],
                    detail::plain(&s("step")),
                    detail::plain(&s("via"))
                )
            }
        },
        other => other.to_string(),
    };
    match event.names.first() {
        Some(name) => format!("{time}  {name} · {what}"),
        None => format!("{time}  {what}"),
    }
}

/// Popup asking to confirm a delete or an abort.
fn render_confirm(frame: &mut Frame, task: &Task, title: &str, note: &str) {
    render_confirm_box(
        frame,
        &format!(
            "#{} {}",
            task.short_id(),
            crate::model::plain(&task.title, 400)
        ),
        title,
        note,
        RED,
    );
}

/// A confirmation that spells out what it is about: the heading, then each detail wrapped to the box (an image
/// reference or a list of tools is read whole, never cut), then the yes / no chips.
fn render_confirm_details(
    frame: &mut Frame,
    title: &str,
    heading: &str,
    details: &[String],
    accent: Color,
) {
    let width = frame.area().width.saturating_sub(4).clamp(20, 68);
    let room = usize::from(width).saturating_sub(6).max(8);
    let mut lines = vec![Line::from(Span::from(truncate(heading, room)).bold())];
    for detail in details {
        let chars: Vec<char> = detail.chars().collect();
        for chunk in chars.chunks(room) {
            lines.push(Line::from(
                Span::from(chunk.iter().collect::<String>()).fg(c(SUBTEXT0)),
            ));
        }
    }
    lines.push(Line::default());
    lines.push(Line::from(vec![
        Span::from(" y ").fg(c(BASE)).bg(c(accent)),
        Span::from(" yes   ").fg(c(SUBTEXT0)),
        Span::from(" n ").fg(c(BASE)).bg(c(ACCENT)),
        Span::from(" no").fg(c(SUBTEXT0)),
    ]));
    let area = centered(
        frame.area(),
        width,
        (lines.len() as u16 + 2).min(frame.area().height),
    );
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(accent)))
        .padding(Padding::horizontal(2))
        .title(Line::from(title).fg(c(accent)).bold());
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// Popup asking to confirm an approval: what is approved and the card, in the delete box's shape.
fn render_approve(frame: &mut Frame, question: &str, task: &Task) {
    render_confirm_box(
        frame,
        question,
        " Approve ",
        &crate::model::plain(&task.title, 400),
        GREEN,
    );
}

/// The box over marked cards at gates: `approve 3 cards? 2 plans · 1 ship`, up to five of them by short id and
/// title (machine text, so plain), then the yes / no chips.
fn render_approve_many(
    frame: &mut Frame,
    app: &App,
    ids: &[(String, &'static str)],
    question: &str,
) {
    const LISTED: usize = 5;
    let width = frame.area().width.saturating_sub(4).clamp(20, 68);
    let room = (width as usize).saturating_sub(6);
    let mut lines = vec![Line::from(
        Span::from(text::ellipsis(question, room)).bold(),
    )];
    for task in ids.iter().filter_map(|(id, _)| app.task(id)).take(LISTED) {
        let label = format!(
            "#{}  {}",
            task.short_id(),
            crate::model::plain(&task.title, 400)
        );
        lines.push(Line::from(
            Span::from(text::ellipsis(&label, room)).fg(c(SUBTEXT0)),
        ));
    }
    if ids.len() > LISTED {
        lines.push(Line::from(
            Span::from(format!("… and {} more", ids.len() - LISTED)).fg(c(SUBTEXT0)),
        ));
    }
    lines.push(Line::default());
    lines.push(Line::from(vec![
        Span::from(" y ").fg(c(BASE)).bg(c(GREEN)),
        Span::from(" yes   ").fg(c(SUBTEXT0)),
        Span::from(" n ").fg(c(BASE)).bg(c(ACCENT)),
        Span::from(" no").fg(c(SUBTEXT0)),
    ]));
    let area = centered(frame.area(), width, lines.len() as u16 + 2);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(GREEN)))
        .padding(Padding::horizontal(2))
        .title(Line::from(" Approve ").fg(c(GREEN)).bold());
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// Popup asking to confirm a PR merge or close, in the same box as a ticket delete: the
/// item's name in bold, what happens in muted text, then the yes / no chips.
fn render_confirm_pr(
    frame: &mut Frame,
    app: &App,
    repo: &str,
    number: u64,
    title: &str,
    note: &str,
    accent: Color,
) {
    let name = app
        .prs
        .prs
        .iter()
        .find(|p| p.repo == repo && p.number == number)
        .map_or(String::new(), |p| {
            format!("  {}", crate::model::plain(&p.title, 400))
        });
    render_confirm_box(
        frame,
        &format!("{repo}#{number}{name}"),
        title,
        note,
        accent,
    );
}

/// A one-line prompt over the task view: 3 rows, bordered, titled with what it asks, near the bottom of
/// the popup so the card stays visible above it. The tail of a long text shows, with the caret.
fn render_prompt(
    frame: &mut Frame,
    app: &App,
    title: &str,
    text: &str,
    placeholder: &str,
    keys_hint: &str,
    accent: Color,
) {
    let popup = detail::popup_area(frame.area(), app.detail_full);
    let width = popup.width.saturating_sub(4).clamp(1, 72);
    let area = Rect::new(
        popup.x + popup.width.saturating_sub(width) / 2,
        popup.bottom().saturating_sub(5),
        width,
        3,
    )
    .intersection(frame.area());
    frame.render_widget(Clear, area);
    let room = (width as usize).saturating_sub(4);
    let typed: String = text
        .chars()
        .rev()
        .take(room.saturating_sub(1))
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .collect();
    let mut spans = vec![Span::from(format!("{typed}▏"))];
    if text.is_empty() && !placeholder.is_empty() {
        spans.push(
            Span::from(format!(
                " {}",
                truncate(placeholder, room.saturating_sub(2))
            ))
            .fg(c(SUBTEXT0)),
        );
    }
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(accent)))
        .padding(Padding::horizontal(1))
        .title(
            Line::from(format!(
                " {} ",
                truncate(title, (width as usize).saturating_sub(4))
            ))
            .fg(c(accent))
            .bold(),
        )
        .title_bottom(
            Line::from(format!(" {keys_hint} "))
                .fg(c(SUBTEXT0))
                .right_aligned(),
        );
    frame.render_widget(Paragraph::new(Line::from(spans)).block(block), area);
}

/// The planning chat: the talk, newest at the bottom, with the draft under it at the gate. `area` is the board's body,
/// so the footer's hints stay visible. Every string in it comes from a model or a person: `detail::plain` first.
pub(crate) fn render_ticket_chat(
    frame: &mut Frame,
    app: &App,
    area: Rect,
    state: &crate::ticket_chat::State,
) {
    use crate::ticket_chat::Phase;
    let plain = detail::plain;
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(
            Line::from(format!(
                " Plan a ticket · {} · {} ",
                plain(&state.repo_name),
                plain(&state.engine)
            ))
            .fg(c(ACCENT))
            .bold(),
        );
    let inner = block.inner(area);
    frame.render_widget(block, area);
    let width = inner.width as usize;

    if state.phase == Phase::PickEngine {
        let mut lines = vec![
            Line::from(Span::from(format!("Plan a ticket in {}", plain(&state.repo_path))).bold()),
            Line::default(),
            Line::from(Span::from("Which engine plans it?").fg(c(SUBTEXT0))),
            Line::default(),
        ];
        for (at, engine) in crate::ticket_chat::ENGINES.iter().enumerate() {
            let on = *engine == state.engine;
            let line = Line::from(vec![
                Span::from(if on { "▶ " } else { "  " }),
                Span::from(format!("{} ", at + 1)).fg(c(ACCENT)),
                Span::from(*engine),
            ]);
            lines.push(if on { line.bold() } else { line });
        }
        frame.render_widget(Paragraph::new(lines), inner);
        return;
    }

    // The scrollback, then the draft when there is a gate.
    let mut body: Vec<Line> = Vec::new();
    for turn in &state.turns {
        let (label, color) = if turn.who == "person" {
            ("you", ACCENT)
        } else {
            ("planner", LAVENDER)
        };
        body.push(Line::from(Span::from(label).fg(c(color)).bold()));
        for line in text::wrap(&plain(&turn.text), width, 2) {
            body.push(Line::from(Span::from(line)));
        }
        body.push(Line::default());
    }
    let at_gate = matches!(
        state.phase,
        Phase::Draft | Phase::Creating | Phase::Created { .. }
    );
    let mut draft_at = None;
    if let (true, Some(draft)) = (at_gate, &state.draft) {
        draft_at = Some(body.len());
        body.push(Line::from(Span::from("Draft ticket").fg(c(GREEN)).bold()));
        body.push(Line::from(Span::from(plain(&draft.title)).bold()));
        for line in text::wrap(&plain(&draft.description), width, 2) {
            body.push(Line::from(Span::from(line)));
        }
        if !draft.criteria.is_empty() {
            body.push(Line::from(Span::from("Criteria").fg(c(SUBTEXT0))));
        }
        for criterion in &draft.criteria {
            for (at, line) in text::wrap(&plain(criterion), width.saturating_sub(2), 0)
                .into_iter()
                .enumerate()
            {
                body.push(Line::from(Span::from(if at == 0 {
                    format!("• {line}")
                } else {
                    format!("  {line}")
                })));
            }
        }
    }

    // The foot: the error, the choices, then the prompt line.
    let mut foot: Vec<Line> = Vec::new();
    if let Some(error) = &state.error {
        foot.push(Line::from(
            Span::from(truncate(&plain(error), width)).fg(c(RED)),
        ));
    }
    if state.phase == Phase::Typing && !state.choices.is_empty() {
        // Each choice gets an equal share of the row, so every `1`-`4` label stays on screen.
        let share = width / state.choices.len();
        let mut spans = Vec::new();
        for (at, choice) in state.choices.iter().enumerate() {
            spans.push(
                Span::from(format!(" {} ", at + 1))
                    .fg(c(BASE))
                    .bg(c(ACCENT)),
            );
            let room = share.saturating_sub(5);
            spans
                .push(Span::from(format!(" {}  ", truncate(&plain(choice), room))).fg(c(SUBTEXT0)));
        }
        foot.push(Line::from(spans));
    }
    let repo = plain(&state.repo_name);
    foot.push(match &state.phase {
        Phase::Typing => Line::from(vec![
            Span::from("> ").fg(c(ACCENT)).bold(),
            Span::from(format!(
                "{}▏",
                input_tail(&plain(&state.input), width.saturating_sub(3))
            )),
        ]),
        Phase::Waiting => {
            let secs = state.waiting_since.map_or(0, |t| t.elapsed().as_secs());
            Line::from(
                Span::from(format!(
                    "thinking… {}:{:02} (esc drops this turn)",
                    secs / 60,
                    secs % 60
                ))
                .fg(c(SUBTEXT0)),
            )
        }
        Phase::Draft => Line::from(
            Span::from(format!(
                "Create this ticket in {repo}? y create · e edit · n keep talking"
            ))
            .fg(c(GREEN))
            .bold(),
        ),
        Phase::Creating => Line::from(Span::from("Creating…").fg(c(SUBTEXT0))),
        Phase::Created { id } => {
            let short = app
                .task(id)
                .map(|t| t.short_id().to_string())
                .unwrap_or_else(|| plain(&id.chars().take(8).collect::<String>()));
            Line::from(
                Span::from(format!("Created {short}. File it in Jira too? y/n"))
                    .fg(c(GREEN))
                    .bold(),
            )
        }
        Phase::ConfirmDiscard => {
            Line::from(Span::from("Discard this talk? y/n").fg(c(YELLOW)).bold())
        }
        Phase::PickEngine => Line::default(),
    });

    let foot_height = (foot.len() as u16).min(inner.height);
    let [talk, foot_area] =
        Layout::vertical([Constraint::Min(0), Constraint::Length(foot_height)]).areas(inner);
    // Newest at the bottom; `scroll` lines up from there, held inside the talk.
    let rows = talk.height as usize;
    let max_scroll = body.len().saturating_sub(rows);
    state.max_scroll.set(max_scroll);
    let mut scroll = state.scroll;
    // Arriving at the gate, a draft taller than the view starts at its heading, not at its tail.
    if state.pin_draft.get()
        && let Some(at) = draft_at
        && body.len() - at > rows
    {
        scroll = body.len() - (at + rows);
        state.pinned_scroll.set(scroll);
    } else {
        state.pin_draft.set(false);
    }
    let end = body.len().saturating_sub(scroll.min(max_scroll));
    let start = end.saturating_sub(rows);
    frame.render_widget(Paragraph::new(body[start..end].to_vec()), talk);
    frame.render_widget(Paragraph::new(foot), foot_area);
}

/// The foreman's popup: the talk's last reply, then one row per suggested action with where it stands.
/// The design report popup: the report's rows from `scroll` down.
fn render_design_report(frame: &mut Frame, report: &crate::design::DesignReport, scroll: usize) {
    let area = centered(
        frame.area(),
        frame.area().width * 9 / 10,
        frame.area().height * 8 / 10,
    );
    frame.render_widget(Clear, area);
    let title = match report {
        crate::design::DesignReport::Spec { .. } => " Design spec ",
        crate::design::DesignReport::Audit { .. } => " Accessibility audit ",
    };
    let lines: Vec<Line> = crate::design::report_lines(report)
        .into_iter()
        .skip(scroll)
        .map(|l| Line::from(Span::from(crate::text::sanitize(&l, false))))
        .collect();
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(title).fg(c(ACCENT)).bold());
    // A long finding wraps; the scroll is by line, so the last line can always be brought to the top.
    frame.render_widget(
        Paragraph::new(lines)
            .block(block)
            .wrap(Wrap { trim: false }),
        area,
    );
}

pub(crate) fn render_foreman(frame: &mut Frame, app: &App, state: &crate::foreman::State) {
    use crate::foreman::{Phase, Status};
    let area = centered(
        frame.area(),
        frame.area().width * 9 / 10,
        frame.area().height * 8 / 10,
    );
    frame.render_widget(Clear, area);
    let width = (area.width as usize).saturating_sub(6);
    let mut lines: Vec<Line> = Vec::new();
    match state.phase {
        Phase::Typing => {
            if !state.reply.is_empty() {
                lines.push(Line::from(Span::from(crate::text::sanitize(
                    &state.reply,
                    false,
                ))));
                lines.push(Line::default());
            }
            lines.push(Line::from(vec![
                Span::from(" ask: ").fg(c(ACCENT)).bold(),
                Span::from(format!("{}▏", state.input)),
            ]));
        }
        Phase::Waiting => lines.push(Line::from(
            Span::from("The foreman is reading the board…").fg(c(SUBTEXT0)),
        )),
        Phase::Walk => {
            lines.push(Line::from(Span::from(crate::text::sanitize(
                &state.reply,
                false,
            ))));
            lines.push(Line::default());
            if state.rows.is_empty() {
                lines.push(Line::from(Span::from("No action to take.").fg(c(SUBTEXT0))));
            }
            for (at, row) in state.rows.iter().enumerate() {
                let (mark, color) = match &row.status {
                    Status::Pending => ("[ ]", SUBTEXT0),
                    Status::Done => ("[done]", GREEN),
                    Status::Skipped => ("[skipped]", SUBTEXT0),
                    Status::Stale => ("[stale: ask again]", YELLOW),
                    Status::Failed(_) => ("[failed]", RED),
                };
                let text = crate::foreman::row_text(&row.action, app.task(&row.action.task_id));
                let mut line = Line::from(vec![
                    Span::from(if at == state.cursor { "▶ " } else { "  " }),
                    Span::from(format!("{mark} ")).fg(c(color)),
                    Span::from(truncate(&text, width.saturating_sub(14))),
                ]);
                if at == state.cursor {
                    line = line.bold();
                }
                lines.push(line);
                if at == state.cursor {
                    let gate = app
                        .task(&row.action.task_id)
                        .and_then(|t| app.approval_gate(t));
                    for text in
                        crate::foreman::payload_lines(&row.action, gate.as_ref().map(|g| g.kind))
                    {
                        lines.push(Line::from(
                            Span::from(format!(
                                "      {}",
                                truncate(&text, width.saturating_sub(8))
                            ))
                            .fg(c(SUBTEXT0)),
                        ));
                    }
                }
                if let Status::Failed(why) = &row.status {
                    lines.push(Line::from(
                        Span::from(format!("      {}", truncate(why, width.saturating_sub(8))))
                            .fg(c(RED)),
                    ));
                }
            }
            if state.dropped > 0 {
                lines.push(Line::default());
                lines.push(Line::from(
                    Span::from(format!(
                        "{} suggestion(s) the board could not take were dropped.",
                        state.dropped
                    ))
                    .fg(c(SUBTEXT0)),
                ));
            }
        }
    }
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(" Foreman ").fg(c(ACCENT)).bold());
    frame.render_widget(
        Paragraph::new(lines)
            .block(block)
            .wrap(Wrap { trim: false }),
        area,
    );
}

fn render_confirm_box(frame: &mut Frame, heading: &str, title: &str, note: &str, accent: Color) {
    let area = centered(frame.area(), 68, 7);
    frame.render_widget(Clear, area);

    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(accent)))
        .padding(Padding::horizontal(2))
        .title(Line::from(title).fg(c(accent)).bold());
    let lines = vec![
        Line::from(Span::from(truncate(heading, 62)).bold()),
        Line::from(Span::from(note).fg(c(SUBTEXT0))),
        Line::default(),
        Line::from(vec![
            Span::from(" y ").fg(c(BASE)).bg(c(accent)),
            Span::from(" yes   ").fg(c(SUBTEXT0)),
            Span::from(" n ").fg(c(BASE)).bg(c(ACCENT)),
            Span::from(" no").fg(c(SUBTEXT0)),
        ]),
    ];
    frame.render_widget(
        Paragraph::new(lines)
            .block(block)
            .wrap(Wrap { trim: false }),
        area,
    );
}

/// The last `width` characters of `text`, with `…` first when the front is cut, so a cursor after it stays on screen.
fn input_tail(text: &str, width: usize) -> String {
    let count = text.chars().count();
    if count <= width {
        return text.to_string();
    }
    let tail: String = text.chars().skip(count - width.saturating_sub(1)).collect();
    format!("…{tail}")
}

/// The `x` menu: each action with the key it maps to.
/// Cuts `text` to `width` characters, ending in `…` when it had to cut.
pub(crate) fn truncate(text: &str, width: usize) -> String {
    if text.chars().count() <= width {
        return text.to_string();
    }
    let kept: String = text.chars().take(width.saturating_sub(1)).collect();
    format!("{kept}…")
}

/// One cell per window: `pick` reads a value out of a window's metrics, `–` while it has none.
fn both(floor: &FloorState, pick: impl Fn(&Metrics) -> String) -> [String; 2] {
    let cell = |m: &Option<Metrics>| m.as_ref().map_or(fmt_ms(None), &pick);
    [cell(&floor.d7), cell(&floor.d30)]
}

fn median_p90(median: Option<f64>, p90: Option<f64>, f: fn(Option<f64>) -> String) -> String {
    format!("{} / {}", f(median), f(p90))
}

/// The Floor table as (label, 7d, 30d) rows. A `None` label marks a section gap.
fn floor_rows(floor: &FloorState) -> Vec<(String, String, String)> {
    let mut rows: Vec<(String, String, String)> = Vec::new();
    let mut add = |label: &str, [a, b]: [String; 2]| rows.push((label.to_string(), a, b));
    add("Tasks closed", both(floor, |m| m.tasks.closed.to_string()));
    add("  created", both(floor, |m| m.tasks.created.to_string()));
    add("  open now", both(floor, |m| m.tasks.open.to_string()));
    add(
        "Needs you / running / queued",
        both(floor, |m| {
            format!(
                "{} / {} / {}",
                m.tasks.waiting_on_you, m.tasks.running, m.tasks.queued
            )
        }),
    );
    add(
        "Cycle time median / p90",
        both(floor, |m| {
            median_p90(
                m.cycle_time_ms.task.median,
                m.cycle_time_ms.task.p90,
                fmt_ms,
            )
        }),
    );
    add(
        "Gates answered · within SLA",
        both(floor, |m| {
            format!("{} · {}", m.gates.answered, fmt_pct(m.gates.within_sla))
        }),
    );
    let mut gate_states: Vec<String> = [&floor.d7, &floor.d30]
        .iter()
        .filter_map(|m| m.as_ref())
        .flat_map(|m| m.gates.wait_ms.keys().cloned())
        .collect();
    gate_states.sort();
    gate_states.dedup();
    for state in gate_states {
        let label = format!(
            "  wait {} median",
            state.trim_start_matches("awaiting_").replace('_', " ")
        );
        let wait = |m: &Metrics| fmt_ms(m.gates.wait_ms.get(&state).and_then(|s| s.median));
        add(&label, both(floor, wait));
    }
    add(
        "First-pass verifying",
        both(floor, |m| fmt_pct(m.first_pass_rate.verifying)),
    );
    add(
        "  ci_watch",
        both(floor, |m| fmt_pct(m.first_pass_rate.ci_watch)),
    );
    add(
        "  implementing",
        both(floor, |m| fmt_pct(m.first_pass_rate.implementing)),
    );
    add(
        "Escalation rate",
        both(floor, |m| fmt_pct(m.escalations.rate)),
    );
    let reasons = [&floor.d7, &floor.d30]
        .iter()
        .filter_map(|m| m.as_ref().map(|m| m.escalations.top_reasons.len().min(3)))
        .max()
        .unwrap_or(0);
    for i in 0..reasons {
        let reason = move |m: &Metrics| {
            m.escalations
                .top_reasons
                .get(i)
                .map_or(String::new(), |r| format!("{}× {}", r.count, r.reason))
        };
        add(
            if i == 0 { "  top reasons" } else { "" },
            both(floor, reason),
        );
    }
    add(
        "Retries/task median / p90",
        both(floor, |m| {
            median_p90(m.retries.per_task.median, m.retries.per_task.p90, |v| {
                v.map_or(fmt_ms(None), |n| {
                    format!("{n:.1}").trim_end_matches(".0").to_string()
                })
            })
        }),
    );
    add(
        "Cost total",
        both(floor, |m| fmt_usd(Some(m.cost.total_usd))),
    );
    add(
        "  per task median",
        both(floor, |m| fmt_usd(m.cost.per_task_usd.median)),
    );
    add(
        "Queue depth · slots · util",
        both(floor, |m| {
            format!(
                "{} · {}/{} · {}",
                m.queue.depth,
                m.queue.slots.active,
                m.queue.slots.max,
                fmt_pct(m.queue.utilisation)
            )
        }),
    );
    rows
}

/// (stage, runs, median, p90, cost) for every stage that appears in either map, by name.
fn stage_rows(m: &Metrics) -> Vec<[String; 5]> {
    let mut names: Vec<&String> = m
        .cycle_time_ms
        .per_stage
        .keys()
        .chain(m.cost.by_stage.keys())
        .collect();
    names.sort();
    names.dedup();
    names
        .into_iter()
        .map(|name| {
            let stats = m.cycle_time_ms.per_stage.get(name);
            [
                name.clone(),
                stats.map_or("–".to_string(), |s| s.runs.to_string()),
                fmt_ms(stats.and_then(|s| s.median)),
                fmt_ms(stats.and_then(|s| s.p90)),
                fmt_usd(m.cost.by_stage.get(name).copied()),
            ]
        })
        .collect()
}

/// The Floor view: 7d and 30d side by side, then a per-stage table (beside it when wide).
/// The Inbox: a header of splits with their counts, then the split's tickets oldest first.
fn render_inbox(frame: &mut Frame, area: Rect, app: &App, inbox: &InboxState) {
    let now = now_secs();
    let mut head = vec![Span::from(" Inbox ").fg(c(ACCENT)).bold()];
    for split in Split::ALL {
        let count = inbox::items(&app.tasks, split, now).len();
        let label = format!(" {} {} ", split.label(), count);
        head.push(if split == inbox.split {
            Span::from(label).fg(c(BASE)).bg(c(ACCENT)).bold()
        } else {
            Span::from(label).fg(c(SUBTEXT0))
        });
        head.push(Span::from(" "));
    }
    let items = inbox::items(&app.tasks, inbox.split, now);
    let mut lines = vec![Line::from(head), Line::default()];
    if items.is_empty() {
        lines.push(Line::from(Span::from("  ✓ caught up").fg(c(GREEN))));
    }
    for (row, &i) in items.iter().enumerate() {
        let task = &app.tasks[i];
        let look = task.look_at(now);
        let selected = row == inbox.cursor.min(items.len().saturating_sub(1));
        let bar = if selected { "▌ " } else { "  " };
        let what = task.reason.clone().unwrap_or_else(|| task.status_label());
        let repo = task
            .repo_name()
            .map(|r| format!("{} · ", crate::model::plain(r, 60)))
            .unwrap_or_default();
        let mut line = vec![
            Span::from(bar).fg(c(ACCENT)),
            Span::from(format!("{} ", look_glyph(look))).fg(look_color(look)),
            Span::from(format!("#{} ", task.short_id())).fg(c(SUBTEXT0)),
            Span::from(repo).fg(c(SUBTEXT0)),
            Span::from(crate::model::plain(&task.title, 400)).bold(),
            Span::from(format!("   {what}")).fg(look_color(look)),
            Span::from(format!(" · {}", age(&task.updated_at, now))).fg(c(SUBTEXT0)),
        ];
        if selected {
            line = line.into_iter().map(|s| s.bg(c(SELECTED_BG))).collect();
        }
        lines.push(Line::from(line));
    }
    frame.render_widget(Paragraph::new(lines), area);
}

/// The PR view: a header of splits with their counts and when GitHub was last polled; the
/// split's PRs oldest first as an aligned list on the left; the selected PR drawn by the same
/// widget the ticket popup uses on the right (from 100 columns; `x` shows it narrower).
/// The Backlog view: the machine's ranking, one row per candidate, the selected one's text and sources beside it.
fn render_backlog(frame: &mut Frame, area: Rect, app: &App, state: &crate::backlog::BacklogState) {
    let now = now_secs();
    let items = &app.backlog_items;
    let selected = state.cursor.min(items.len().saturating_sub(1));
    let [list_area, detail_area] =
        Layout::horizontal([Constraint::Percentage(60), Constraint::Percentage(40)]).areas(area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .title(Line::from(format!(" Backlog {} ", items.len())).bold());
    let inner = block.inner(list_area);
    let mut lines = Vec::new();
    if items.is_empty() {
        lines.push(Line::from(Span::from("  ✓ nothing waiting").fg(c(GREEN))));
    }
    let visible = (inner.height as usize).max(1);
    let start = selected
        .saturating_sub(visible / 2)
        .min(items.len().saturating_sub(visible));
    for (row, item) in items.iter().enumerate().skip(start).take(visible) {
        let text = truncate(&item.row(now), inner.width.saturating_sub(2) as usize);
        lines.push(if row == selected {
            Line::from(
                Span::from(format!("▸ {text}"))
                    .fg(c(BASE))
                    .bg(c(ACCENT))
                    .bold(),
            )
        } else {
            Line::from(Span::from(format!("  {text}")).fg(c(SUBTEXT0)))
        });
    }
    frame.render_widget(Paragraph::new(lines).block(block), list_area);
    let side = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(MUTED)))
        .padding(Padding::horizontal(1))
        .title(Line::from(" Item ").bold());
    let lines = match items.get(selected) {
        Some(item) => {
            let mut lines = vec![Line::from(
                Span::from(crate::detail::plain(&item.title).replace('\n', " ")).bold(),
            )];
            lines.push(Line::from(
                Span::from(format!(
                    "size {} · demand {} · score {:.2}{}",
                    crate::detail::plain(&item.size),
                    item.demand,
                    item.score,
                    if item.stale { " · stale" } else { "" }
                ))
                .fg(c(SUBTEXT0)),
            ));
            if let Some(repo) = &item.repo {
                lines.push(Line::from(
                    Span::from(format!("repo {}", crate::detail::plain(repo))).fg(c(SUBTEXT0)),
                ));
            }
            lines.extend(
                item.source_lines()
                    .into_iter()
                    .map(|s| Line::from(Span::from(format!("from {s}")).fg(c(SUBTEXT0)))),
            );
            lines.extend(
                item.blocked_lines()
                    .into_iter()
                    .map(|s| Line::from(Span::from(format!("⛔ {s}")).fg(c(RED)))),
            );
            lines.push(Line::default());
            lines.extend(
                crate::detail::plain(&item.text)
                    .lines()
                    .take(12)
                    .map(|l| Line::from(l.to_string())),
            );
            lines
        }
        None => vec![Line::from(Span::from("nothing selected").fg(c(SUBTEXT0)))],
    };
    frame.render_widget(
        Paragraph::new(lines).block(side).wrap(Wrap { trim: false }),
        detail_area,
    );
}

/// The Economy view: facts, tools and the loop guard as one list under headings; the row's detail, the cost and the envelopes beside it.
fn render_economy(frame: &mut Frame, area: Rect, app: &App, state: &crate::economy::EconomyState) {
    let data = &app.economy_data;
    let rows = data.rows();
    let selected = state.cursor.min(rows.len().saturating_sub(1));
    let [list_area, detail_area] =
        Layout::horizontal([Constraint::Percentage(60), Constraint::Percentage(40)]).areas(area);
    let name = state
        .repo
        .trim_end_matches('/')
        .rsplit('/')
        .next()
        .unwrap_or_default();
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .title(
            Line::from(format!(
                " Economy {} ",
                crate::detail::plain(name).replace('\n', " ")
            ))
            .bold(),
        );
    let inner = block.inner(list_area);
    let width = inner.width.saturating_sub(2) as usize;
    // One display line per row, a heading line where the section changes; the cursor's line decides what scrolls into view.
    let mut display: Vec<Line> = Vec::new();
    let mut at = 0;
    let mut section = "";
    for (i, row) in rows.iter().enumerate() {
        if row.section != section {
            section = row.section;
            display.push(Line::from(Span::from(section).fg(c(BLUE)).bold()));
        }
        if i == selected {
            at = display.len();
        }
        let text = truncate(&row.text, width);
        display.push(if i == selected {
            Line::from(
                Span::from(format!("▸ {text}"))
                    .fg(c(BASE))
                    .bg(c(ACCENT))
                    .bold(),
            )
        } else {
            Line::from(Span::from(format!("  {text}")).fg(c(SUBTEXT0)))
        });
    }
    if display.is_empty() {
        display.push(Line::from(
            Span::from("  nothing learned yet").fg(c(SUBTEXT0)),
        ));
    }
    let visible = (inner.height as usize).max(1);
    let start = at
        .saturating_sub(visible / 2)
        .min(display.len().saturating_sub(visible));
    let shown: Vec<Line> = display.into_iter().skip(start).take(visible).collect();
    frame.render_widget(Paragraph::new(shown).block(block), list_area);
    let side = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(MUTED)))
        .padding(Padding::horizontal(1))
        .title(Line::from(" Detail ").bold());
    let mut lines: Vec<Line> = match rows.get(selected) {
        Some(row) => data
            .detail_lines(row)
            .into_iter()
            .enumerate()
            .map(|(i, l)| {
                if i == 0 {
                    Line::from(Span::from(l).bold())
                } else {
                    Line::from(Span::from(l).fg(c(SUBTEXT0)))
                }
            })
            .collect(),
        None => vec![Line::from(Span::from("nothing selected").fg(c(SUBTEXT0)))],
    };
    lines.push(Line::default());
    lines.push(Line::from(Span::from("Cost").fg(c(BLUE)).bold()));
    lines.extend(
        data.cost_lines()
            .into_iter()
            .map(|l| Line::from(Span::from(l).fg(c(SUBTEXT0)))),
    );
    frame.render_widget(
        Paragraph::new(lines).block(side).wrap(Wrap { trim: false }),
        detail_area,
    );
}

/// The Tickets view: one row per ticket in scope, the selected one's scores, links and waiting draft beside it.
fn render_tickets(frame: &mut Frame, area: Rect, app: &App, state: &crate::tickets::TicketsState) {
    let items = &app.ticket_items;
    let selected = state.cursor.min(items.len().saturating_sub(1));
    let [list_area, detail_area] =
        Layout::horizontal([Constraint::Percentage(60), Constraint::Percentage(40)]).areas(area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .title(Line::from(format!(" Tickets {} ", items.len())).bold());
    let inner = block.inner(list_area);
    let mut lines = Vec::new();
    if items.is_empty() {
        lines.push(Line::from(Span::from("  ✓ nothing held").fg(c(GREEN))));
    }
    let visible = (inner.height as usize).max(1);
    let start = selected
        .saturating_sub(visible / 2)
        .min(items.len().saturating_sub(visible));
    for (row, item) in items.iter().enumerate().skip(start).take(visible) {
        let text = truncate(&item.row(), inner.width.saturating_sub(2) as usize);
        lines.push(if row == selected {
            Line::from(
                Span::from(format!("▸ {text}"))
                    .fg(c(BASE))
                    .bg(c(ACCENT))
                    .bold(),
            )
        } else {
            Line::from(Span::from(format!("  {text}")).fg(c(SUBTEXT0)))
        });
    }
    frame.render_widget(Paragraph::new(lines).block(block), list_area);
    let side = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(MUTED)))
        .padding(Padding::horizontal(1))
        .title(Line::from(" Ticket ").bold());
    let lines = match items.get(selected) {
        Some(item) => item.detail_lines().into_iter().map(Line::from).collect(),
        None => vec![Line::from(Span::from("nothing selected").fg(c(SUBTEXT0)))],
    };
    frame.render_widget(
        Paragraph::new(lines).block(side).wrap(Wrap { trim: false }),
        detail_area,
    );
}

/// The Compliance view: the drafts grouped by kind (waiting first, posted and ignored dim), the selected one's target, error and text beside them.
fn render_compliance(
    frame: &mut Frame,
    area: Rect,
    app: &App,
    state: &crate::compliance::ComplianceState,
) {
    let items = &app.compliance_items;
    let selected = state.cursor.min(items.len().saturating_sub(1));
    let [list_area, detail_area] =
        Layout::horizontal([Constraint::Percentage(45), Constraint::Percentage(55)]).areas(area);
    let waiting = crate::compliance::waiting_count(items);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .title(Line::from(format!(" Compliance {waiting} waiting ")).bold());
    let inner = block.inner(list_area);
    // One line per draft, a heading before each kind; `at` is where the selected draft landed.
    let mut lines = Vec::new();
    let mut at = 0;
    let mut kind = None;
    for (row, item) in items.iter().enumerate() {
        if kind != Some(item.kind.as_str()) {
            kind = Some(item.kind.as_str());
            let of_kind = items.iter().filter(|d| d.kind == item.kind);
            let open = of_kind.clone().filter(|d| d.waiting()).count();
            lines.push(Line::from(
                Span::from(format!(
                    "{} ({open} of {})",
                    crate::compliance::kind_label(&item.kind),
                    of_kind.count()
                ))
                .fg(c(ACCENT))
                .bold(),
            ));
        }
        let text = truncate(&item.row(), inner.width.saturating_sub(4) as usize);
        if row == selected {
            at = lines.len();
            lines.push(Line::from(
                Span::from(format!("▸ {text}"))
                    .fg(c(BASE))
                    .bg(c(ACCENT))
                    .bold(),
            ));
        } else {
            let color = if item.settled() { MUTED } else { SUBTEXT0 };
            lines.push(Line::from(Span::from(format!("  {text}")).fg(c(color))));
        }
    }
    if items.is_empty() {
        lines.push(Line::from(
            Span::from("  ✓ no drafts, nothing waits for you").fg(c(GREEN)),
        ));
    }
    let visible = (inner.height as usize).max(1);
    let start = at
        .saturating_sub(visible / 2)
        .min(lines.len().saturating_sub(visible));
    let lines: Vec<Line> = lines.into_iter().skip(start).take(visible).collect();
    frame.render_widget(Paragraph::new(lines).block(block), list_area);

    let side = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(MUTED)))
        .padding(Padding::horizontal(1))
        .title(Line::from(" Draft ").bold());
    let inner = side.inner(detail_area);
    let lines: Vec<Line> = match items.get(selected) {
        Some(item) => {
            let mut lines: Vec<Line> = item
                .head_lines()
                .into_iter()
                .enumerate()
                .map(|(i, l)| match (i, l.starts_with('⚠')) {
                    (_, true) => Line::from(Span::from(l).fg(c(RED)).bold()),
                    (0, _) => Line::from(Span::from(l).bold()),
                    _ => Line::from(Span::from(l).fg(c(SUBTEXT0))),
                })
                .collect();
            lines.push(Line::default());
            lines.extend(crate::text::markdown(&item.text, inner.width as usize, 0));
            lines
        }
        None => vec![Line::from(Span::from("nothing selected").fg(c(SUBTEXT0)))],
    };
    // The text scrolls, but never past its last line.
    let scroll = (state.scroll as usize).min(lines.len().saturating_sub(inner.height as usize));
    frame.render_widget(
        Paragraph::new(lines).block(side).scroll((scroll as u16, 0)),
        detail_area,
    );
}

/// The draft's text in the editor, over the view.
fn render_compliance_editor(
    frame: &mut Frame,
    app: &App,
    area: &TextArea<'static>,
    vim: &crate::vim::Vim,
) {
    let rect = centered(
        frame.area(),
        frame.area().width * 9 / 10,
        frame.area().height * 8 / 10,
    );
    frame.render_widget(Clear, rect);
    let (label, mode_color) = match vim.mode() {
        crate::vim::Mode::Normal => (" NORMAL ", ACCENT),
        crate::vim::Mode::Insert => (" INSERT ", GREEN),
    };
    let mut area = area.clone();
    if let Some(block) = area.block() {
        let block = block
            .clone()
            .border_type(BorderType::Rounded)
            .border_style(Style::new().fg(c(mode_color)))
            .title(Line::from(format!("· {} ", keys::editor_line(app))).fg(c(SUBTEXT0)))
            .title_bottom(Line::from(label).bold().fg(c(mode_color)).left_aligned());
        area.set_block(block);
    }
    area.set_cursor_line_style(Style::new().bg(c(SURFACE0)));
    area.set_selection_style(Style::new().bg(c(SURFACE1)));
    area.set_cursor_style(Style::new().bg(c(mode_color)).fg(c(BASE)));
    frame.render_widget(&area, rect);
}

fn render_pulls(frame: &mut Frame, area: Rect, app: &App, state: &PullsState) {
    let now = now_secs();
    let counts = pulls::counts(&app.prs.prs, &app.prs_all.prs, state.repo.as_deref());
    let mut head = vec![Span::from(" Pulls ").fg(c(ACCENT)).bold()];
    // Up front too: a filter that hides rows must never be out of sight.
    if let Some(repo) = &state.repo {
        head.push(
            Span::from(format!("repo: {repo} (F clears) "))
                .fg(c(YELLOW))
                .bold(),
        );
    }
    if app.prs_polling || app.prs_all_polling {
        // Up front, where a narrow terminal still shows it.
        head.push(
            Span::from(format!("{} polling GitHub… ", spinner()))
                .fg(c(YELLOW))
                .bold(),
        );
    }
    for (i, split) in PrSplit::ALL.iter().enumerate() {
        if i > 0 {
            head.push(Span::from("│").fg(c(MUTED)));
        }
        let label = format!(" {} {} ", split.label(), counts[i]);
        head.push(if *split == state.split {
            Span::from(label).fg(c(BASE)).bg(c(ACCENT)).bold()
        } else {
            Span::from(label).fg(c(SUBTEXT0))
        });
    }
    let mut polled_below = None;
    if !app.prs_polling && !app.prs_all_polling {
        let polled = match app.prs.polled_at.as_deref().and_then(unix_secs) {
            Some(at) => format!("polled {} ago", age_secs(now.saturating_sub(at))),
            None => "not polled yet".to_string(),
        };
        // Seven tabs leave a 120-column header no room for this: it drops to its own line then.
        let polled = Span::from(format!("  {polled}")).fg(c(SUBTEXT0));
        let head_line = Line::from(head.clone());
        if head_line.width() + polled.width() <= area.width as usize {
            head.push(polled);
        } else {
            polled_below = Some(Line::from(polled));
        }
    }
    let mut top = vec![Line::from(head)];
    top.extend(polled_below);
    let error = if state.split == PrSplit::AllRepos {
        &app.prs_all.error
    } else {
        &app.prs.error
    };
    if let Some(error) = error {
        top.push(Line::from(Span::from(format!(" ⚠ {error}")).fg(c(RED))));
    }
    // A clone can take minutes: its progress, and how a failed one ended, stay in sight.
    top.extend(app.clones().into_iter().filter_map(|c| clone_line(c, now)));
    let [head_area, body] =
        Layout::vertical([Constraint::Length(top.len() as u16), Constraint::Min(0)]).areas(area);
    frame.render_widget(Paragraph::new(top), head_area);

    let shown = pulls::source(&app.prs.prs, &app.prs_all.prs, state.split);
    let items = pulls::items(shown, state.split, state.repo.as_deref());
    let selected = state.cursor.min(items.len().saturating_sub(1));
    let wide = body.width >= PULLS_DETAIL_FROM;
    let [list_area, detail_area] = if wide {
        Layout::horizontal([Constraint::Min(0), Constraint::Length(PULLS_DETAIL_WIDTH)]).areas(body)
    } else {
        Layout::horizontal([Constraint::Min(0), Constraint::Length(0)]).areas(body)
    };

    let list_block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .title(Line::from(format!(" {} {} ", state.split.label(), items.len())).bold());
    let inner = list_block.inner(list_area);
    let mut lines = Vec::new();
    // The every-repo list could not be had or refreshed: say why above whatever list the board still has, and instead of a cheerful "nothing here".
    let note = (state.split == PrSplit::AllRepos)
        .then_some(app.prs_all_note.as_ref())
        .flatten();
    if let Some(note) = note {
        lines.push(Line::from(Span::from(format!("  {note}")).fg(c(YELLOW))));
    }
    if items.is_empty() && note.is_none() {
        if app.slack_snapshot.scope.as_deref() == Some("opted_in")
            && app.slack_snapshot.opted_in == Some(0)
        {
            lines.push(Line::from(Span::from("  nothing is opted in: watch a channel with W, or list it in conversation.channels of a repository's luna.yaml").fg(c(SUBTEXT0))));
        } else {
            lines.push(Line::from(Span::from("  ✓ nothing here").fg(c(GREEN))));
        }
    }
    // A window of rows around the cursor, so a long split never hides the selected PR.
    let visible = (inner.height as usize).saturating_sub(lines.len()).max(1);
    let start = selected
        .saturating_sub(visible / 2)
        .min(items.len().saturating_sub(visible));
    for (row, &i) in items.iter().enumerate().skip(start).take(visible) {
        lines.push(pr_row(
            &shown[i],
            row == selected,
            inner.width as usize,
            now,
            app.cloning(&shown[i].repo).is_some(),
        ));
    }
    frame.render_widget(Paragraph::new(lines).block(list_block), list_area);

    if wide {
        let pr = items.get(selected).map(|&i| &shown[i]);
        let block = Block::bordered()
            .border_type(BorderType::Rounded)
            .border_style(Style::new().fg(c(MUTED)))
            .padding(Padding::horizontal(1))
            .title(
                Line::from(pr.map_or(" PR ".to_string(), |pr| format!(" {} ", pr.key()))).bold(),
            );
        let lines = match pr {
            Some(pr) => pr_detail_lines(pr, now),
            None => vec![Line::from(Span::from("nothing selected").fg(c(SUBTEXT0)))],
        };
        frame.render_widget(
            Paragraph::new(lines)
                .block(block)
                .wrap(Wrap { trim: false }),
            detail_area,
        );
    }
}

/// From this width the PR view keeps a detail pane beside the list.
const PULLS_DETAIL_FROM: u16 = 100;
const PULLS_DETAIL_WIDTH: u16 = 46;

/// One PR as a row of fixed columns: the checks glyph, the repo's colour bar and name (after
/// the owner's `/`; the whole slug when there is none), the
/// number, the title (the only field ever cut), the age, and a tag (⚙ a task runs, ⌂ no
/// checkout). Everything else lives in the detail pane.
/// Room for `◐ threads`, the longest tag.
const PR_TAG_WIDTH: usize = 9;

/// What the PR task is doing, in a word or two.
fn pr_work_label(route: &str) -> &'static str {
    match route {
        "ci_fix" => "ci fix",
        "review" => "review",
        "address" => "threads",
        _ => "working",
    }
}

/// The PR view's line for a clone: how long a running one has gone, or why a failed one stopped. A landed one is a toast.
fn clone_line(clone: &crate::model::CloneStatus, now: u64) -> Option<Line<'static>> {
    if clone.is_cloning() {
        let since = unix_secs(&clone.started_at).map_or(0, |at| now.saturating_sub(at));
        Some(Line::from(
            Span::from(format!(
                " {} cloning {} into {} · {}",
                spinner(),
                clone.repo,
                clone.dest,
                age_secs(since)
            ))
            .fg(c(YELLOW))
            .bold(),
        ))
    } else if clone.is_failed() {
        Some(Line::from(
            Span::from(format!(
                " ⚠ clone of {} failed: {}",
                clone.repo,
                clone.error_line()
            ))
            .fg(c(RED)),
        ))
    } else {
        None
    }
}

fn pr_row(
    pr: &PullRequest,
    selected: bool,
    width: usize,
    now: u64,
    cloning: bool,
) -> Line<'static> {
    let (glyph, checks_color) = match pr.checks.state.as_str() {
        "failure" => ("✗", RED),
        "pending" => ("◐", YELLOW),
        "success" => ("✓", GREEN),
        _ => ("·", SUBTEXT0),
    };
    let repo_name = pr.repo.rsplit('/').next().unwrap_or(&pr.repo);
    let repo_colour = REPO_COLOURS[repo_colour_slot(repo_name)];
    // A task at work reads as a spinner and what it is doing, bold yellow, so a row that is busy
    // stands out from the list; ⌂ marks a repo with no clone.
    let (tag, tag_color) = match (&pr.task, pr.local_path.is_some()) {
        // A card only watching the PR runs nothing: no spinner, and a plain colour.
        (Some(task), _) if task.state == "pr_watch" => ("◌ watching".to_string(), SUBTEXT0),
        (Some(task), _) => (
            format!("{} {}", spinner(), pr_work_label(&task.route)),
            YELLOW,
        ),
        // The checkout is on its way: not read-only, not there yet.
        (None, _) if cloning => (format!("{} cloning", spinner()), YELLOW),
        (None, false) => ("⌂".to_string(), SUBTEXT0),
        _ => (String::new(), SUBTEXT0),
    };
    let number = format!("#{}", pr.number);
    let age = age(&pr.updated_at, now);
    // sel(2) glyph(2) bar(1) repo(10) gap(1) number(5) gap(1) title gap(2) age(3) gap(2) tag(9)
    let fixed = 2 + 2 + 1 + 10 + 1 + 5 + 1 + 2 + 3 + 2 + PR_TAG_WIDTH;
    let room = width.saturating_sub(fixed).max(4);
    let mut spans = vec![
        Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
        Span::from(format!("{glyph} ")).fg(c(checks_color)),
        Span::from("▌").fg(c(repo_colour)),
        Span::from(format!("{:<10} ", truncate(repo_name, 10))).fg(c(repo_colour)),
        Span::from(format!("{number:>5} ")).fg(c(SUBTEXT0)),
        Span::from(format!(
            "{:<room$}",
            truncate(&crate::model::plain(&pr.title, 400), room)
        ))
        .bold(),
        Span::from(format!("  {age:>3}  ")).fg(c(SUBTEXT0)),
        Span::from(format!("{tag:<PR_TAG_WIDTH$}"))
            .fg(c(tag_color))
            .bold(),
    ];
    if selected {
        spans = spans.into_iter().map(|s| s.bg(c(SELECTED_BG))).collect();
    }
    Line::from(spans)
}

/// The PR widget, then the four keys with whether each is on and why not.
fn pr_detail_lines(pr: &PullRequest, now: u64) -> Vec<Line<'static>> {
    let mut lines = detail::pr_widget(pr, now);
    lines.push(Line::default());
    for key in PrKey::ALL {
        let label = key
            .label()
            .split(':')
            .next()
            .unwrap_or(key.label())
            .split(" (")
            .next()
            .unwrap_or("");
        match pulls::blocker(pr, key) {
            None => lines.push(Line::from(vec![
                Span::from(format!("{} ", key.key()))
                    .fg(c(BASE))
                    .bg(c(ACCENT)),
                Span::from(format!(" {label:<8}")).bold(),
                Span::from("  ready").fg(c(GREEN)),
            ])),
            Some(why) => lines.push(Line::from(vec![
                Span::from(format!("{} ", key.key()))
                    .fg(c(BASE))
                    .bg(c(MUTED)),
                Span::from(format!(" {label:<8}")).fg(c(SUBTEXT0)),
                Span::from(format!("  off: {why}")).fg(c(SUBTEXT0)),
            ])),
        }
    }
    lines
}

/// Where to clone a repo the machine has no checkout of: the folders under the repos root.
fn render_clone_prompt(frame: &mut Frame, repo: &str, query: &str, all: &[String], cursor: usize) {
    const VISIBLE_ROWS: usize = 10;
    let area = centered(frame.area(), 90, VISIBLE_ROWS as u16 + 7);
    frame.render_widget(Clear, area);
    let name = repo.rsplit('/').next().unwrap_or(repo);
    let matches = App::matching_repos(all, query);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(format!(" clone {repo} into … ")).bold());
    let mut lines = vec![
        Line::from(Span::from(format!("No checkout of {repo}. Pick a folder; it lands at <folder>/{name}. esc keeps it read-only.")).fg(c(SUBTEXT0))),
        Line::from(vec![Span::from(" search: ").fg(c(ACCENT)).bold(), Span::from(format!("{query}▏"))]),
        Line::default(),
    ];
    if matches.is_empty() {
        lines.push(Line::from(Span::from("  no matches").fg(c(SUBTEXT0))));
    } else {
        let start = cursor
            .saturating_sub(VISIBLE_ROWS / 2)
            .min(matches.len().saturating_sub(VISIBLE_ROWS));
        for (i, folder) in matches.iter().enumerate().skip(start).take(VISIBLE_ROWS) {
            let selected = i == cursor;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            lines.push(Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(format!("{folder}/{name}")).style(style),
            ]));
        }
    }
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `f` in the PR view: the repos in both lists, filter-as-you-type, in the clone prompt's style.
fn render_pr_repo_filter(frame: &mut Frame, query: &str, all: &[String], cursor: usize) {
    const VISIBLE_ROWS: usize = 10;
    let area = centered(frame.area(), 70, VISIBLE_ROWS as u16 + 6);
    frame.render_widget(Clear, area);
    let matches = App::matching_repos(all, query);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(" show one repo ").bold());
    let mut lines = vec![
        Line::from(vec![
            Span::from(" search: ").fg(c(ACCENT)).bold(),
            Span::from(format!("{query}▏")),
        ]),
        Line::default(),
    ];
    if matches.is_empty() {
        lines.push(Line::from(Span::from("  no matches").fg(c(SUBTEXT0))));
    } else {
        let start = cursor
            .saturating_sub(VISIBLE_ROWS / 2)
            .min(matches.len().saturating_sub(VISIBLE_ROWS));
        for (i, repo) in matches.iter().enumerate().skip(start).take(VISIBLE_ROWS) {
            let selected = i == cursor;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            lines.push(Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(repo.to_string()).style(style),
            ]));
        }
    }
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `x` in the PR view: the PR drawn by the shared widget, then the four keys for it; an off
/// key says why under it. On a terminal too narrow for the detail pane this is where the
/// detail shows.
fn render_pr_actions(frame: &mut Frame, app: &App, cursor: usize) {
    let Some(pr) = app.pr_under_cursor() else {
        return;
    };
    let widget = detail::pr_widget(&pr, now_secs());
    render_menu(
        frame,
        format!(" {} ", pr.key()),
        widget,
        &keys::menu(app, Scope::Pulls),
        cursor,
        0,
    );
}

/// An `x` menu: the item's widget (when the view gives one), then the registry's rows for it,
/// the dim ones with why they are off. The cursor's row is bright; a dim row keeps its grey.
fn render_menu(
    frame: &mut Frame,
    title: String,
    widget: Vec<Line<'static>>,
    rows: &[(&keys::Binding, Avail)],
    cursor: usize,
    min_width: u16,
) {
    let reasons = rows
        .iter()
        .filter(|(_, a)| matches!(a, Avail::Off(_)))
        .count();
    let longest = rows
        .iter()
        .map(|(b, a)| match a {
            Avail::Off(why) => b.label.chars().count().max(why.chars().count() + 4),
            _ => b.label.chars().count(),
        })
        .chain(widget.iter().map(|l| l.width().min(70)))
        .max()
        .unwrap_or(40);
    let gap = usize::from(!widget.is_empty());
    let height = widget.len() + gap + rows.len() + reasons;
    let width = (longest as u16 + 12)
        .max(min_width)
        .min(frame.area().width.saturating_sub(2));
    let area = centered(
        frame.area(),
        width,
        (height as u16 + 4).min(frame.area().height),
    );
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(title).bold());
    let mut lines: Vec<Line> = widget;
    if gap == 1 {
        lines.push(Line::default());
    }
    for (i, (binding, avail)) in rows.iter().enumerate() {
        let selected = i == cursor;
        let style = match (selected, avail) {
            (_, Avail::Off(_)) => Style::new().fg(c(MUTED)),
            (true, _) => Style::new().fg(c(ACCENT)).bold(),
            (false, _) => Style::new(),
        };
        lines.push(Line::from(vec![
            Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
            Span::from(format!("{:<4}", binding.menu_keys())).fg(c(SUBTEXT0)),
            Span::from(binding.label).style(style),
        ]));
        if let Avail::Off(why) = avail {
            lines.push(Line::from(
                Span::from(format!("      ↳ {why}")).fg(c(MUTED)),
            ));
        }
    }
    frame.render_widget(
        Paragraph::new(lines)
            .block(block)
            .wrap(Wrap { trim: false }),
        area,
    );
}

/// The Slack view: a header strip of splits with their counts, when Slack was last polled and
/// how the socket is; the split's items as an aligned list on the left; the selected item's
/// pane on the right (from 100 columns; `x` shows it narrower).
fn render_slack(frame: &mut Frame, area: Rect, app: &App, state: &SlackState) {
    let now = now_secs();
    let snapshot = &app.slack_snapshot;
    let counts = slack::counts(&snapshot.items);
    let narrow = area.width < SLACK_DETAIL_FROM;
    let mut head = vec![Span::from(" Slack ").fg(c(ACCENT)).bold()];
    if app.slack_polling {
        head.push(
            Span::from(format!("{} polling Slack… ", spinner()))
                .fg(c(YELLOW))
                .bold(),
        );
    }
    for (i, split) in SlackSplit::ALL.iter().enumerate() {
        if i > 0 {
            head.push(Span::from("│").fg(c(MUTED)));
        }
        let name = if narrow {
            split.label_narrow()
        } else {
            split.label()
        };
        let label = format!(" {name} {} ", counts[i]);
        head.push(if *split == state.split {
            Span::from(label).fg(c(BASE)).bg(c(ACCENT)).bold()
        } else {
            Span::from(label).fg(c(SUBTEXT0))
        });
    }
    if !app.slack_polling {
        let polled = match snapshot.polled_at.as_deref().and_then(unix_secs) {
            Some(at) => format!("polled {} ago", age_secs(now.saturating_sub(at))),
            None => "not polled yet".to_string(),
        };
        head.push(Span::from(format!("  {polled}")).fg(c(SUBTEXT0)));
    }
    match snapshot.socket.as_str() {
        "connected" => head.push(Span::from("  ⚡ live").fg(c(GREEN))),
        "disconnected" => head.push(Span::from("  ⚡ socket down").fg(c(YELLOW))),
        _ => {}
    }
    let overdue = slack::overdue_count(&snapshot.items);
    if overdue > 0 {
        head.push(
            Span::from(format!("  ‼ {overdue} overdue"))
                .fg(c(RED))
                .bold(),
        );
    }
    let mut top = vec![Line::from(head)];
    if let Some(error) = &snapshot.error {
        top.push(Line::from(Span::from(format!(" ⚠ {error}")).fg(c(RED))));
    }
    let [head_area, body] =
        Layout::vertical([Constraint::Length(top.len() as u16), Constraint::Min(0)]).areas(area);
    frame.render_widget(Paragraph::new(top), head_area);

    let items = slack::items(&snapshot.items, state.split);
    let selected = state.cursor.min(items.len().saturating_sub(1));
    let wide = body.width >= SLACK_DETAIL_FROM;
    let [list_area, detail_area] = if wide {
        Layout::horizontal([Constraint::Min(0), Constraint::Length(SLACK_DETAIL_WIDTH)]).areas(body)
    } else {
        Layout::horizontal([Constraint::Min(0), Constraint::Length(0)]).areas(body)
    };

    let list_block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .title(Line::from(format!(" {} {} ", state.split.label(), items.len())).bold());
    let inner = list_block.inner(list_area);
    let mut lines = Vec::new();
    if items.is_empty() {
        lines.push(Line::from(Span::from("  ✓ nothing here").fg(c(GREEN))));
    }
    for (row, &i) in items.iter().enumerate() {
        lines.push(slack_row(
            &snapshot.items[i],
            row == selected,
            inner.width as usize,
            now,
        ));
    }
    frame.render_widget(Paragraph::new(lines).block(list_block), list_area);

    if wide {
        let item = items.get(selected).map(|&i| &snapshot.items[i]);
        let block = Block::bordered()
            .border_type(BorderType::Rounded)
            .border_style(Style::new().fg(c(MUTED)))
            .padding(Padding::horizontal(1))
            .title(
                Line::from(item.map_or(" message ".to_string(), |i| {
                    format!(" {} ", i.channel_label())
                }))
                .bold(),
            );
        let lines = match item {
            Some(item) => slack_detail_lines(item, snapshot.sla_for(item.priority()), now),
            None => vec![Line::from(Span::from("nothing selected").fg(c(SUBTEXT0)))],
        };
        frame.render_widget(
            Paragraph::new(lines)
                .block(block)
                .wrap(Wrap { trim: false }),
            detail_area,
        );
    }
}

/// From this width the Slack view keeps a detail pane beside the list.
const SLACK_DETAIL_FROM: u16 = 100;
const SLACK_DETAIL_WIDTH: u16 = 48;

/// `P0` red, `P1` yellow, `P2` plain, `P3` and untriaged muted.
fn priority_style(priority: Option<&str>) -> Style {
    match priority {
        Some("P0") => Style::new().fg(c(RED)).bold(),
        Some("P1") => Style::new().fg(c(YELLOW)),
        Some("P2") => Style::new(),
        _ => Style::new().fg(c(SUBTEXT0)),
    }
}

/// The tag after the age, two glyphs from `↺` came back after you cleared it, `⚙` already a
/// ticket, `⎇` inside a thread; an overdue item puts `‼` in front of them and takes a third.
fn slack_tag(item: &SlackItem) -> String {
    let mut tag = String::new();
    let room = if item.overdue { 3 } else { 2 };
    for (on, glyph) in [
        (item.overdue, '‼'),
        (item.reopened_at.is_some(), '↺'),
        (item.task_id().is_some(), '⚙'),
        (item.thread_ts.is_some(), '⎇'),
    ] {
        if on && tag.chars().count() < room {
            tag.push(glyph);
        }
    }
    while tag.chars().count() < room {
        tag.push(' ');
    }
    tag
}

/// One item as a row of fixed columns: the priority, the channel's colour bar and name, the
/// author, triage's summary (the only field ever cut, `×N` when a thread collapsed into it),
/// the age, and the tag. Everything else lives in the detail pane. Past its reply SLA the
/// summary and the age go red and the tag leads with `‼`; inside five minutes of it the age
/// goes yellow.
fn slack_row(item: &SlackItem, selected: bool, width: usize, now: u64) -> Line<'static> {
    let channel = item.channel_label();
    let channel_colour = REPO_COLOURS[repo_colour_slot(&item.channel.name)];
    let author = format!("@{}", item.author.name);
    let mut summary = item.summary().to_string();
    if item.count > 1 {
        summary.push_str(&format!(" ×{}", item.count));
    }
    let tag = slack_tag(item);
    let tag_colour = if item.overdue {
        RED
    } else if item.reopened_at.is_some() {
        YELLOW
    } else {
        SUBTEXT0
    };
    let (summary_style, age_style) = if item.overdue {
        (
            Style::new().fg(c(RED)).bold(),
            Style::new().fg(c(RED)).bold(),
        )
    } else if item.due_soon(now) {
        (Style::new().bold(), Style::new().fg(c(YELLOW)))
    } else {
        (Style::new().bold(), Style::new().fg(c(SUBTEXT0)))
    };
    // sel(2) prio(3) bar(1) channel(16) gap(1) author(9) gap(1) summary gap(2) age(3) gap(1) tag(2, 3 overdue)
    let fixed = 2 + 3 + 1 + 16 + 1 + 9 + 1 + 2 + 3 + 1 + tag.chars().count();
    let room = width.saturating_sub(fixed).max(4);
    let mut spans = vec![
        Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
        Span::from(format!("{:<3}", item.priority().unwrap_or("·")))
            .style(priority_style(item.priority())),
        Span::from("▌").fg(c(channel_colour)),
        Span::from(format!("{:<16} ", truncate(&channel, 16))).fg(c(channel_colour)),
        Span::from(format!("{:<9} ", truncate(&author, 9))).fg(c(SUBTEXT0)),
        Span::from(format!("{:<room$}", truncate(&summary, room))).style(summary_style),
        Span::from(format!("  {:>3} ", item.age(now))).style(age_style),
        Span::from(tag).fg(c(tag_colour)),
    ];
    if selected {
        spans = spans.into_iter().map(|s| s.bg(c(SELECTED_BG))).collect();
    }
    Line::from(spans)
}

/// The item as the pane and the actions menu draw it: where and who, when the reply is due
/// under `sla` (its priority's, in seconds; 0 for none), the context, the message, and
/// triage's verdict with why, links and draft.
fn slack_widget(item: &SlackItem, sla: u64, now: u64) -> Vec<Line<'static>> {
    let muted = |text: String| Line::from(Span::from(text).fg(c(SUBTEXT0)));
    let field = |name: &str, text: String| {
        Line::from(vec![
            Span::from(format!("{name:<9}")).fg(c(SUBTEXT0)),
            Span::from(text),
        ])
    };
    let mut head = format!(
        "{} · @{} · {} ago",
        item.channel_label(),
        item.author.name,
        item.age(now)
    );
    if item.thread_ts.is_some() {
        head.push_str(&format!(" · thread ({} replies)", item.replies));
    }
    if item.count > 1 {
        head.push_str(&format!(" · {} messages", item.count));
    }
    let mut lines = vec![muted(head)];
    if let Some(due) = item.due_label(now) {
        let target = match (item.priority(), sla) {
            (Some(p), 0) => format!(" ({p})"),
            (Some(p), secs) => format!(" ({p} · {} SLA)", age_secs(secs)),
            (None, _) => String::new(),
        };
        let style = if item.overdue {
            Style::new().fg(c(RED)).bold()
        } else {
            Style::new()
        };
        lines.push(Line::from(vec![
            Span::from(format!("{:<9}", "due")).fg(c(SUBTEXT0)),
            Span::from(format!("{due}{target}")).style(style),
        ]));
    }
    if item.reopened_at.is_some() {
        lines.push(Line::from(
            Span::from("new since you cleared it").fg(c(YELLOW)).bold(),
        ));
    }
    lines.push(Line::default());
    for (name, text) in slack::conversation_lines(item, now)
        .into_iter()
        .filter(|(n, _)| *n != "waiting")
    {
        let style = if name == "asks you" || name == "knock-out" {
            Style::new().fg(c(YELLOW))
        } else {
            Style::new()
        };
        lines.push(Line::from(vec![
            Span::from(format!("{name:<9}")).fg(c(SUBTEXT0)),
            Span::from(text).style(style),
        ]));
    }
    for message in &item.context {
        lines.push(muted(format!("@{}  {}", message.user.name, message.text)));
    }
    lines.push(Line::from(Span::from(item.text.clone()).bold()));
    lines.push(Line::default());
    match &item.triage {
        Some(triage) => {
            let expects = if triage.expects_reply {
                " · reply expected"
            } else {
                ""
            };
            let by = if triage.by == "rules" {
                " · by rule"
            } else {
                ""
            };
            let hand = if triage.overridden { " · yours" } else { "" };
            lines.push(Line::from(vec![
                Span::from(format!("{:<9}", "triage")).fg(c(SUBTEXT0)),
                Span::from(triage.priority.clone()).style(priority_style(Some(&triage.priority))),
                Span::from(format!(" · {}{expects}{by}{hand}", triage.category)),
            ]));
            if !triage.why.is_empty() {
                lines.push(field("why", triage.why.clone()));
            }
            let mut links: Vec<String> = Vec::new();
            if let Some(pr) = &item.linked.pr {
                links.push(format!(
                    "{}#{} ({})",
                    pr.repo,
                    pr.number,
                    pr.split.replace('_', " ")
                ));
            }
            for r in &triage.refs {
                if !links.iter().any(|l| l.starts_with(&r.reference)) {
                    links.push(r.reference.clone());
                }
            }
            if !links.is_empty() {
                lines.push(field("links", links.join(" · ")));
            }
            if let Some(deadline) = &triage.deadline {
                lines.push(field("deadline", deadline.clone()));
            }
            if let Some((_, waiting)) = slack::conversation_lines(item, now)
                .into_iter()
                .find(|(n, _)| *n == "waiting")
            {
                lines.push(field("waiting", waiting));
            }
            // The waiting draft's own text first (the one a reply sends), else the classifier's reply.
            let waiting = item
                .draft
                .as_ref()
                .map(|d| d.text.as_str())
                .filter(|d| !d.is_empty());
            if let Some(draft) = waiting.or(triage.draft.as_deref().filter(|d| !d.is_empty())) {
                lines.push(Line::default());
                lines.push(field("draft", crate::detail::plain(draft)));
            }
        }
        None => lines.push(field("triage", "not yet".to_string())),
    }
    if let Some(task) = item.task_id() {
        lines.push(field(
            "ticket",
            format!("#{}", crate::model::short_id(task)),
        ));
    }
    lines
}

/// The widget, then every key with whether it is on and why not.
fn slack_detail_lines(item: &SlackItem, sla: u64, now: u64) -> Vec<Line<'static>> {
    let mut lines = slack_widget(item, sla, now);
    lines.push(Line::default());
    for key in SlackKey::ALL {
        let label = key.short();
        match slack::blocker(item, key) {
            None => lines.push(Line::from(vec![
                Span::from(format!("{} ", key.key()))
                    .fg(c(BASE))
                    .bg(c(ACCENT)),
                Span::from(format!(" {label:<8}")).bold(),
                Span::from("  ready").fg(c(GREEN)),
            ])),
            Some(why) => lines.push(Line::from(vec![
                Span::from(format!("{} ", key.key()))
                    .fg(c(BASE))
                    .bg(c(MUTED)),
                Span::from(format!(" {label:<8}")).fg(c(SUBTEXT0)),
                Span::from(format!("  off: {why}")).fg(c(SUBTEXT0)),
            ])),
        }
    }
    lines
}

/// `x` in the Slack view: the item drawn by the widget, then its keys; an off key says why
/// under it. On a terminal too narrow for the pane this is where the detail shows.
fn render_slack_actions(frame: &mut Frame, app: &App, cursor: usize) {
    let Some(item) = app.slack_under_cursor() else {
        return;
    };
    let widget = slack_widget(
        item,
        app.slack_snapshot.sla_for(item.priority()),
        now_secs(),
    );
    render_menu(
        frame,
        format!(" {} · @{} ", item.channel_label(), item.author.name),
        widget,
        &keys::menu(app, Scope::Slack),
        cursor,
        0,
    );
}

/// The reply editor: the text on top, the thread's last messages under a `context` rule, so
/// what you answer stays in view. ctrl+s posts it as you.
fn render_slack_reply(
    frame: &mut Frame,
    app: &App,
    id: &str,
    area: &TextArea<'static>,
    vim: &crate::vim::Vim,
    nudge: bool,
) {
    let rect = centered(
        frame.area(),
        frame.area().width * 9 / 10,
        frame.area().height * 8 / 10,
    );
    frame.render_widget(Clear, rect);
    let item = app.slack_item(id);
    let (label, mode_color) = match vim.mode() {
        crate::vim::Mode::Normal => (" NORMAL ", ACCENT),
        crate::vim::Mode::Insert => (" INSERT ", GREEN),
    };
    let verb = if nudge { "nudge" } else { "reply" };
    let title = match item {
        Some(item) if nudge => format!(
            " nudge · {} · opens with @{} ",
            item.channel_label(),
            item.author.name
        ),
        Some(item) if item.thread_ts.is_some() => format!(
            " reply · {} · thread with @{} ",
            item.channel_label(),
            item.author.name
        ),
        Some(item) => format!(
            " reply · {} · to @{} ",
            item.channel_label(),
            item.author.name
        ),
        None => format!(" {verb} "),
    };
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(mode_color)))
        .padding(Padding::horizontal(1))
        .title(Line::from(title).bold())
        .title(Line::from(format!("· {} ", keys::editor_line(app))).fg(c(SUBTEXT0)))
        .title_top(
            Line::from(" ctrl+s send  esc back ")
                .fg(c(SUBTEXT0))
                .right_aligned(),
        )
        .title_bottom(Line::from(label).bold().fg(c(mode_color)).left_aligned());
    let inner = block.inner(rect);
    frame.render_widget(block, rect);

    let context: Vec<&crate::model::SlackMessage> = item
        .map(|i| i.context.iter().rev().take(3).rev().collect())
        .unwrap_or_default();
    let context_rows = if context.is_empty() {
        0
    } else {
        (context.len() as u16 + 1).min(inner.height / 2)
    };
    let [text_area, context_area] =
        Layout::vertical([Constraint::Min(1), Constraint::Length(context_rows)]).areas(inner);

    let mut area = area.clone();
    area.set_block(Block::default());
    area.set_cursor_line_style(Style::new().bg(c(SURFACE0)));
    area.set_selection_style(Style::new().bg(c(SURFACE1)));
    area.set_cursor_style(Style::new().bg(c(mode_color)).fg(c(BASE)));
    frame.render_widget(&area, text_area);

    if context_rows > 0 {
        let rule = format!(
            "─ context {}",
            "─".repeat((context_area.width as usize).saturating_sub(10))
        );
        let mut lines = vec![Line::from(Span::from(rule).fg(c(MUTED)))];
        for message in context {
            lines.push(Line::from(
                Span::from(format!("@{:<7} {}", message.user.name, message.text)).fg(c(SUBTEXT0)),
            ));
        }
        frame.render_widget(
            Paragraph::new(lines).wrap(Wrap { trim: false }),
            context_area,
        );
    }
}

/// `W`: the handles, broadcasts, keywords and channels the inbox treats as addressed to you.
fn render_slack_watches(frame: &mut Frame, app: &App, state: &SlackState) {
    let watches = &app.slack_snapshot.watches;
    let cursor = state
        .watches
        .as_ref()
        .map_or(0, |w| w.cursor)
        .min(watches.len().saturating_sub(1));
    let width = 96.min(frame.area().width.saturating_sub(2));
    let height = (watches.len().max(1) as u16 + 6).min(frame.area().height.saturating_sub(2));
    let area = centered(frame.area(), width, height);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(1))
        .title(Line::from(" Watches ").bold())
        .title_bottom(
            Line::from(" n add  e floor  d delete  space on/off  esc ")
                .fg(c(SUBTEXT0))
                .right_aligned(),
        );
    let mut lines = Vec::new();
    if watches.is_empty() {
        lines.push(Line::from(
            Span::from("  nothing watched yet").fg(c(SUBTEXT0)),
        ));
    }
    for (i, watch) in watches.iter().enumerate() {
        let selected = i == cursor;
        let (state_label, state_colour) = if watch.enabled {
            ("on ", GREEN)
        } else {
            ("off", SUBTEXT0)
        };
        let label_style = match (selected, watch.enabled) {
            (true, _) => Style::new().fg(c(ACCENT)).bold(),
            (false, true) => Style::new(),
            (false, false) => Style::new().fg(c(SUBTEXT0)),
        };
        let builtin = if watch.builtin { " · built-in" } else { "" };
        lines.push(Line::from(vec![
            Span::from(if selected { "› " } else { "  " }).fg(c(ACCENT)),
            Span::from(format!("{state_label}  ")).fg(c(state_colour)),
            Span::from(format!("{:<22}", truncate(&watch.label, 22))).style(label_style),
            Span::from(format!("{:<11}", watch.kind)).fg(c(SUBTEXT0)),
            Span::from(format!("{:<10}", truncate(&watch.value, 10))).fg(c(SUBTEXT0)),
            Span::from(format!("{}{builtin}", slack::watch_scope(watch))).fg(c(SUBTEXT0)),
        ]));
    }
    lines.push(Line::default());
    lines.push(Line::from(
        Span::from(
            "n: type @handle, #channel or a word · usergroups and channels autocomplete from Slack",
        )
        .fg(c(SUBTEXT0)),
    ));
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `n` in Watches: the query, what kind of watch it makes, and the completions it matches.
fn render_slack_watch_add(frame: &mut Frame, app: &App, query: &str, cursor: usize) {
    const VISIBLE_ROWS: usize = 8;
    let area = centered(
        frame.area(),
        70.min(frame.area().width.saturating_sub(2)),
        VISIBLE_ROWS as u16 + 6,
    );
    frame.render_widget(Clear, area);
    let (kind, text) = slack::watch_kind_of(query);
    let matches = app.slack_watch_matches(query);
    let cursor = cursor.min(matches.len().saturating_sub(1));
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(" add a watch ").bold());
    let what = match kind {
        "usergroup" => "a user group: mentions of it count as mentions of you",
        "channel" => "a channel: every message in it, as FYI",
        _ if text.is_empty() => "@handle, #channel, or a word to watch for",
        _ => "a keyword, matched case-insensitively everywhere",
    };
    let mut lines = vec![
        Line::from(vec![
            Span::from(" watch: ").fg(c(ACCENT)).bold(),
            Span::from(format!("{query}▏")),
        ]),
        Line::from(Span::from(format!(" {what}")).fg(c(SUBTEXT0))),
        Line::default(),
    ];
    if kind == "keyword" {
        if !text.is_empty() {
            lines.push(Line::from(vec![
                Span::from("▌ ").fg(c(ACCENT)),
                Span::from(text.to_string()).fg(c(ACCENT)).bold(),
            ]));
        }
    } else if matches.is_empty() {
        lines.push(Line::from(
            Span::from(if app.slack_catalog_loading() {
                "  loading…"
            } else {
                "  no matches"
            })
            .fg(c(SUBTEXT0)),
        ));
    } else {
        let start = cursor
            .saturating_sub(VISIBLE_ROWS / 2)
            .min(matches.len().saturating_sub(VISIBLE_ROWS));
        for (i, option) in matches.iter().enumerate().skip(start).take(VISIBLE_ROWS) {
            let selected = i == cursor;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            lines.push(Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(format!("{:<28}", option.label)).style(style),
                Span::from(option.id.clone()).fg(c(SUBTEXT0)),
            ]));
        }
    }
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `Z`: why the ticket is archived. The reasons the machine knows, one per line.
fn render_archive_reason(frame: &mut Frame, task: &Task, cursor: usize) {
    let area = centered(
        frame.area(),
        52,
        crate::model::ARCHIVE_REASONS.len() as u16 + 4,
    );
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(format!(" archive #{} — why? ", task.short_id())).bold());
    let lines: Vec<Line> = crate::model::ARCHIVE_REASONS
        .iter()
        .enumerate()
        .map(|(i, (name, means))| {
            let selected = i == cursor;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(format!("{}  ", i + 1)).fg(c(SUBTEXT0)),
                Span::from(format!("{name:<14}")).style(style),
                Span::from(*means).fg(c(SUBTEXT0)),
            ])
        })
        .collect();
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `e` on the Review page: `edit   p the plan   c the cases   t the ticket`, over the task.
fn render_edit_choice(frame: &mut Frame, task: &Task, detail: Option<&crate::model::TaskDetail>) {
    let area = centered(frame.area(), 40, 7);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(format!(" edit #{} ", task.short_id())).bold());
    let plan = detail
        .is_some_and(|d| d.task.id == task.id && d.latest_approval("awaiting_approval").is_some());
    let row = |key: &'static str, what: &'static str, on: bool| {
        let style = if on {
            Style::new()
        } else {
            Style::new().fg(c(SUBTEXT0))
        };
        Line::from(vec![
            Span::from(format!("{key}  ")).fg(c(ACCENT)).bold(),
            Span::from(what).style(style),
        ])
    };
    let lines = vec![
        row("p", "the plan", plan),
        row("c", "the cases", true),
        row("t", "the ticket", true),
    ];
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `E`: the reason the escalation really had, one of the six, one per line.
fn render_escalation_reason(frame: &mut Frame, task: &Task, cursor: usize) {
    let area = centered(
        frame.area(),
        64,
        crate::model::ESCALATION_REASONS.len() as u16 + 4,
    );
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(format!(" escalation #{}: why, really? ", task.short_id())).bold());
    let lines: Vec<Line> = crate::model::ESCALATION_REASONS
        .iter()
        .enumerate()
        .map(|(i, (name, means))| {
            let selected = i == cursor;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(format!("{}  ", i + 1)).fg(c(SUBTEXT0)),
                Span::from(format!("{name:<17}")).style(style),
                Span::from(*means).fg(c(SUBTEXT0)),
            ])
        })
        .collect();
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `T`: the Triage Record's five correctable fields, each with the value the picker is on; a value off the record's own is marked.
fn render_record_edit(frame: &mut Frame, task: &Task, field: usize, picks: &[usize; 5]) {
    let area = centered(
        frame.area(),
        52,
        crate::model::RECORD_FIELDS.len() as u16 + 4,
    );
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(format!(" correct the record of #{} ", task.short_id())).bold());
    let lines: Vec<Line> = crate::model::RECORD_FIELDS
        .iter()
        .enumerate()
        .map(|(i, (key, label, values))| {
            let selected = i == field;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            let value = values[picks[i]];
            let changed = task
                .record
                .as_ref()
                .is_some_and(|r| r.value_of(key) != Some(value));
            Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(format!("{label:<14}")).fg(c(SUBTEXT0)),
                Span::from(format!("◂ {value} ▸")).style(style),
                Span::from(if changed { "  (you)" } else { "" }).fg(c(YELLOW)),
            ])
        })
        .collect();
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `p` in the Compliance view: the repositories the machine knows, one line each; enter answers the questionnaire again from that wiki.
fn render_compliance_pick(frame: &mut Frame, repos: &[String], cursor: usize) {
    let area = centered(frame.area(), 64, repos.len().min(12) as u16 + 4);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(" answer from which repository's wiki? ").bold());
    let top = cursor.saturating_sub(11);
    let lines: Vec<Line> = repos
        .iter()
        .enumerate()
        .skip(top)
        .take(12)
        .map(|(i, repo)| {
            let selected = i == cursor;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(crate::detail::plain(repo)).style(style),
            ])
        })
        .collect();
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `c` and `L`: the machine's own list, one line each; nothing here posts.
fn render_slack_pick(frame: &mut Frame, app: &App, id: &str, relation: bool, cursor: usize) {
    let Some(item) = app.slack_item(id) else {
        return;
    };
    let (title, rows): (&str, Vec<String>) = if relation {
        (
            " about which work? ",
            slack::relation_choices(item)
                .into_iter()
                .map(|c| c.label)
                .collect(),
        )
    } else {
        (
            " what kind of thread? ",
            slack::KINDS.iter().map(|k| k.to_string()).collect(),
        )
    };
    let area = centered(frame.area(), 64, rows.len() as u16 + 4);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(title).bold());
    let lines: Vec<Line> = rows
        .iter()
        .enumerate()
        .map(|(i, row)| {
            let selected = i == cursor;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(row.clone()).style(style),
            ])
        })
        .collect();
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

fn render_slack_dismiss(frame: &mut Frame) {
    let area = centered(frame.area(), 40, 7);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(" why dismiss the draft? ").bold());
    let lines = vec![
        Line::from(vec![
            Span::from("n  ").fg(c(SUBTEXT0)),
            Span::from("no reply needed"),
        ]),
        Line::from(vec![
            Span::from("b  ").fg(c(SUBTEXT0)),
            Span::from("a reply was needed, not this one"),
        ]),
        Line::from(vec![
            Span::from("s  ").fg(c(SUBTEXT0)),
            Span::from("skip: no reason"),
        ]),
    ];
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

fn render_slack_snooze(frame: &mut Frame, cursor: usize) {
    let area = centered(frame.area(), 36, slack::SNOOZE_OPTIONS.len() as u16 + 4);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(" snooze until ").bold());
    let lines: Vec<Line> = slack::SNOOZE_OPTIONS
        .iter()
        .enumerate()
        .map(|(i, option)| {
            let selected = i == cursor;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(format!("{}  ", i + 1)).fg(c(SUBTEXT0)),
                Span::from(*option).style(style),
            ])
        })
        .collect();
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `E` in the Engines section: the default, then each engine the stage may run on; one this
/// machine has no credential for is dim with what is missing, and the cursor skips it.
fn render_engine_picker(
    frame: &mut Frame,
    pack: &crate::model::PackInfo,
    choices: &[crate::model::EngineChoice],
    cursor: usize,
) {
    let width = 72.min(frame.area().width.saturating_sub(2));
    let area = centered(frame.area(), width, choices.len() as u16 + 4);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(format!(" {} runs on ", pack.id)).bold());
    let lines: Vec<Line> = choices
        .iter()
        .enumerate()
        .map(|(i, choice)| {
            let selected = i == cursor;
            let mut spans = vec![Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT))];
            match &choice.off {
                Some(why) => spans.extend([
                    Span::from(choice.label.clone()).fg(c(MUTED)),
                    Span::from(format!("  {why}")).fg(c(MUTED)),
                ]),
                None if selected => {
                    spans.push(Span::from(choice.label.clone()).fg(c(ACCENT)).bold())
                }
                None => spans.push(Span::from(choice.label.clone())),
            }
            Line::from(spans)
        })
        .collect();
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `t`: the ticket about to be made, with the title and repo it gets.
fn render_slack_task(frame: &mut Frame, app: &App, id: &str, title: &str, repo: Option<&str>) {
    let width = 80.min(frame.area().width.saturating_sub(2));
    let area = centered(frame.area(), width, 8);
    frame.render_widget(Clear, area);
    let channel = app
        .slack_item(id)
        .map(SlackItem::channel_label)
        .unwrap_or_default();
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(format!(" ticket from {channel}? ")).bold());
    let field = |name: &str, text: String| {
        Line::from(vec![
            Span::from(format!("{name:<7}")).fg(c(SUBTEXT0)),
            Span::from(text),
        ])
    };
    let lines = vec![
        field("title", title.to_string()),
        field(
            "repo",
            repo.map_or(
                "none guessed; you pick one right after".to_string(),
                str::to_string,
            ),
        ),
        Line::from(
            Span::from("the message and its thread become the description; the ticket links back")
                .fg(c(SUBTEXT0)),
        ),
        Line::default(),
        Line::from(vec![
            Span::from(" y ").fg(c(BASE)).bg(c(ACCENT)),
            Span::from(" create  ").fg(c(SUBTEXT0)),
            Span::from(" n ").fg(c(BASE)).bg(c(ACCENT)),
            Span::from(" cancel").fg(c(SUBTEXT0)),
        ]),
    ];
    frame.render_widget(
        Paragraph::new(lines)
            .block(block)
            .wrap(Wrap { trim: false }),
        area,
    );
}

/// The Floor's Slack block: items and replies by priority over 7d / 30d, how many of the 7d
/// replies came inside their SLA (count and share), how long a reply took (7d), the share
/// answered within an hour, and the SLA targets in force.
fn slack_metric_lines(
    d7: &SlackMetrics,
    d30: &SlackMetrics,
    head_style: Style,
    label_style: Style,
) -> Vec<Line<'static>> {
    let pair = |a: u64, b: u64| format!("{a} / {b}");
    let seconds = |v: Option<f64>| fmt_ms(v.map(|s| s * 1000.0));
    let mut out = vec![Line::from(
        Span::from(format!(
            " {:<14}{:>8}{:>8}{:>12}{:>16}",
            "Slack · 7d / 30d", "items", "replied", "within SLA", "median / p90"
        ))
        .style(head_style),
    )];
    for p in SLACK_PRIORITIES {
        let stats = d7.time_to_reply.get(p);
        let (within, share) = d7.within_sla_of(p);
        out.push(Line::from(vec![
            Span::from(format!(" {p:<14}")).style(priority_style(Some(p))),
            Span::from(format!(
                "{:>8}{:>8}{:>12}{:>16}",
                pair(
                    d7.items.get(p).copied().unwrap_or(0),
                    d30.items.get(p).copied().unwrap_or(0)
                ),
                pair(
                    d7.replied.get(p).copied().unwrap_or(0),
                    d30.replied.get(p).copied().unwrap_or(0)
                ),
                format!("{within} · {}", fmt_pct(share)),
                format!(
                    "{} / {}",
                    seconds(stats.and_then(|s| s.median)),
                    seconds(stats.and_then(|s| s.p90))
                ),
            )),
        ]));
    }
    out.push(Line::from(vec![
        Span::from(format!(" {:<14}", "within 1h")).style(label_style),
        Span::from(format!(
            "{:>8}{:>8}",
            fmt_pct(d7.within_hour_rate()),
            fmt_pct(d30.within_hour_rate())
        )),
        Span::from(format!(
            "{:>28}",
            format!("{} / {} items", d7.total_items(), d30.total_items())
        ))
        .style(label_style),
    ]));
    out.push(Line::from(vec![
        Span::from(format!(" {:<14}", "SLA targets")).style(label_style),
        Span::from(format!("{} (P0/P1/P2/P3)", sla_targets(&d7.sla))).style(label_style),
    ]));
    out
}

/// The Digest: what changed since the board was last open, by group, newest first.
fn render_digest(frame: &mut Frame, area: Rect, app: &App, digest: &DigestState) {
    let now = now_secs();
    let since = app.last_seen_secs.map_or("ever".to_string(), |s| {
        format!("{} ago", age_secs(now.saturating_sub(s)))
    });
    let entries = digest::entries(&app.tasks, app.last_seen_secs);
    let mut lines = vec![Line::from(
        Span::from(format!(
            " Digest · since {since} · {} change(s)",
            entries.len()
        ))
        .fg(c(ACCENT))
        .bold(),
    )];
    if entries.is_empty() {
        lines.push(Line::default());
        lines.push(Line::from(Span::from("  ✓ nothing new").fg(c(GREEN))));
    }
    let cursor = digest.cursor.min(entries.len().saturating_sub(1));
    let mut last_group = None;
    for (row, (group, i)) in entries.iter().enumerate() {
        if last_group != Some(*group) {
            lines.push(Line::default());
            lines.push(Line::from(
                Span::from(format!(" {}", group.label()))
                    .fg(c(SUBTEXT0))
                    .bold(),
            ));
            last_group = Some(*group);
        }
        let task = &app.tasks[*i];
        let look = task.look_at(now);
        let selected = row == cursor;
        let what = task.reason.clone().unwrap_or_else(|| task.status_label());
        let repo = task
            .repo_name()
            .map(|r| format!("{r} · "))
            .unwrap_or_default();
        let mut line = vec![
            Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
            Span::from(format!("{} ", look_glyph(look))).fg(look_color(look)),
            Span::from(format!("#{} ", task.short_id())).fg(c(SUBTEXT0)),
            Span::from(repo).fg(c(SUBTEXT0)),
            Span::from(crate::model::plain(&task.title, 400)).bold(),
            Span::from(format!("   {what}")).fg(look_color(look)),
            Span::from(format!(" · {}", age(&task.updated_at, now))).fg(c(SUBTEXT0)),
        ];
        if selected {
            line = line.into_iter().map(|s| s.bg(c(SELECTED_BG))).collect();
        }
        lines.push(Line::from(line));
    }
    frame.render_widget(Paragraph::new(lines), area);
}

/// A small centered box with one line of text, for a yes/no that has no single ticket.
fn render_note(frame: &mut Frame, title: &str, note: &str) {
    let width = (note.len() as u16 + 6)
        .min(frame.area().width.saturating_sub(4))
        .max(20);
    let area = centered(frame.area(), width, 5);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .title(title)
        .padding(Padding::horizontal(1));
    frame.render_widget(Paragraph::new(note).block(block), area);
}

fn render_floor(frame: &mut Frame, area: Rect, floor: &FloorState) {
    let label_style = Style::new().fg(c(SUBTEXT0));
    let head_style = Style::new().fg(c(ACCENT)).bold();
    let since = |m: &Option<Metrics>| {
        m.as_ref()
            .map_or("…".to_string(), |m| m.since.chars().take(10).collect())
    };
    let scope = floor
        .focused_name()
        .map_or(String::new(), |name| format!(" {name} ·"));
    let mut lines = vec![Line::from(
        Span::from(format!(
            " Floor ·{scope} since {} (7d) · {} (30d)",
            since(&floor.d7),
            since(&floor.d30)
        ))
        .style(head_style),
    )];
    if floor.d7.is_none() && floor.d30.is_none() {
        lines.push(Line::from(
            Span::from(" no numbers yet; R to retry").style(label_style),
        ));
    }

    // The per-repo table takes the bottom when there is more than one repo to compare, the
    // per-engine one sits above it once there are numbers.
    // A repository with no task numbers yet still has a health panel (and a row to focus), so the table is sized by either.
    let repo_height = if floor.repos.is_empty() && floor.health.is_empty() {
        0
    } else {
        (floor.focusable() as u16 + 3 + floor.health.len() as u16 * 3).min(area.height / 2)
    };
    let engine_rows = floor_engine_rows(floor);
    let engine_height = match (&floor.d7, &floor.by_engine) {
        (None, _) => 0,
        (Some(_), None) => 2,
        (Some(_), Some(_)) => (engine_rows.len() as u16 + 2).min(area.height / 3),
    };
    let [top, engine_area, repo_area] = Layout::vertical([
        Constraint::Min(0),
        Constraint::Length(engine_height),
        Constraint::Length(repo_height),
    ])
    .areas(area);
    if engine_height > 0 {
        render_floor_engines(
            frame,
            engine_area,
            floor.by_engine.is_some(),
            &engine_rows,
            head_style,
            label_style,
        );
    }
    let wide = top.width >= 110;
    let [table_area, stage_area] = if wide {
        Layout::horizontal([Constraint::Percentage(55), Constraint::Percentage(45)]).areas(top)
    } else {
        Layout::vertical([
            Constraint::Length(lines.len() as u16 + floor_rows(floor).len() as u16 + 1),
            Constraint::Min(0),
        ])
        .areas(top)
    };
    if repo_height > 0 {
        render_floor_repos(frame, repo_area, floor, head_style, label_style);
    }

    let label_w = 31usize;
    let col_w = (table_area.width as usize).saturating_sub(label_w + 1) / 2;
    let line_of = |label: &str, a: &str, b: &str, style: Style| {
        Line::from(vec![
            Span::from(format!(
                " {:<w$}",
                truncate(label, label_w - 1),
                w = label_w - 1
            ))
            .style(label_style),
            Span::from(format!(
                "{:<w$}",
                truncate(a, col_w.saturating_sub(1)),
                w = col_w
            ))
            .style(style),
            Span::from(truncate(b, col_w.saturating_sub(1))).style(style),
        ])
    };
    lines.push(line_of("", "7d", "30d", head_style));
    for (label, a, b) in floor_rows(floor) {
        lines.push(line_of(&label, &a, &b, Style::new()));
    }
    frame.render_widget(Paragraph::new(lines), table_area);

    let Some(window) = floor.d7.as_ref().or(floor.d30.as_ref()) else {
        return;
    };
    let which = if floor.d7.is_some() { "7d" } else { "30d" };
    let stages = stage_rows(window);
    // The Slack block takes the bottom of the stage area when there is one and it fits.
    let slack_lines = floor
        .slack
        .as_ref()
        .map(|(d7, d30)| slack_metric_lines(d7, d30, head_style, label_style))
        .unwrap_or_default();
    let slack_height = slack_lines.len() as u16 + 1;
    let [stage_area, slack_area] = if !slack_lines.is_empty()
        && stage_area.height >= slack_height + 4
    {
        Layout::vertical([Constraint::Min(0), Constraint::Length(slack_height)]).areas(stage_area)
    } else {
        Layout::vertical([Constraint::Min(0), Constraint::Length(0)]).areas(stage_area)
    };
    if slack_area.height > 0 {
        let [_, slack_body] =
            Layout::vertical([Constraint::Length(1), Constraint::Min(0)]).areas(slack_area);
        frame.render_widget(Paragraph::new(slack_lines), slack_body);
    }
    let room = (stage_area.height as usize).saturating_sub(1);
    let mut out = vec![Line::from(
        Span::from(format!(
            " {:<14}{:>5}{:>8}{:>8}{:>9}",
            format!("stage · {which}"),
            "runs",
            "median",
            "p90",
            "cost"
        ))
        .style(head_style),
    )];
    for row in stages
        .iter()
        .take(room.saturating_sub(usize::from(stages.len() > room)))
    {
        out.push(Line::from(format!(
            " {:<14}{:>5}{:>8}{:>8}{:>9}",
            truncate(&row[0], 13),
            row[1],
            row[2],
            row[3],
            row[4]
        )));
    }
    if stages.len() > room {
        let hidden = stages.len() - room.saturating_sub(1);
        out.push(Line::from(
            Span::from(format!(" … +{hidden} more")).style(label_style),
        ));
    }
    frame.render_widget(Paragraph::new(out), stage_area);
}

/// The engine table's lines: each engine with runs over 7d, then each one with only a month's
/// spend or a cap; whether it is at its cap rides along.
fn floor_engine_rows(floor: &FloorState) -> Vec<(String, bool)> {
    let row = |name: &str, cells: [String; 6], info: Option<&EngineInfo>| {
        let [runs, first, esc, limited, turns, cost] = cells;
        let month = info.and_then(EngineInfo::month_line).unwrap_or_default();
        let text = format!(
            "  {:<16}{runs:>6}{first:>12}{esc:>5}{limited:>9}{turns:>7}{cost:>9}   {month}",
            truncate(name, 15)
        );
        (text, info.is_some_and(EngineInfo::at_cap))
    };
    let info = |id: &str| floor.engines.iter().find(|e| e.id == id);
    let ran = floor.by_engine.as_deref().unwrap_or_default();
    let mut rows: Vec<(String, bool)> = ran
        .iter()
        .map(|r| {
            let turns = r.mean_turns.map_or("–".to_string(), |t| format!("{t:.1}"));
            let cells = [
                r.stage_runs.to_string(),
                fmt_pct(r.first_pass_rate),
                r.escalations.to_string(),
                r.rate_limited.to_string(),
                turns,
                fmt_usd(Some(r.cost_usd)),
            ];
            row(r.name(), cells, r.engine.as_deref().and_then(info))
        })
        .collect();
    let idle = floor.engines.iter().filter(|e| {
        !ran.iter()
            .any(|r| r.engine.as_deref() == Some(e.id.as_str()))
    });
    for e in
        idle.filter(|e| e.budget_usd.is_some() || e.spent_this_month_usd.is_some_and(|s| s > 0.0))
    {
        rows.push(row(
            &e.id,
            std::array::from_fn(|_| "–".to_string()),
            Some(e),
        ));
    }
    rows
}

/// Cost per engine over 7d and each engine's month against its cap; an engine at its cap reads
/// red. A machine from before engines gets one line saying so.
fn render_floor_engines(
    frame: &mut Frame,
    area: Rect,
    reported: bool,
    rows: &[(String, bool)],
    head_style: Style,
    label_style: Style,
) {
    if !reported {
        let note = " engines · the machine does not report engines";
        frame.render_widget(
            Paragraph::new(Line::from(Span::from(note).style(label_style))),
            area,
        );
        return;
    }
    let head = format!(
        "  {:<16}{:>6}{:>12}{:>5}{:>9}{:>7}{:>9}   {}",
        "engine · 7d", "runs", "first-pass", "esc", "limited", "turns", "cost", "month / cap"
    );
    let mut out = vec![Line::from(Span::from(head).style(head_style))];
    for (text, at_cap) in rows.iter().take((area.height as usize).saturating_sub(1)) {
        out.push(Line::from(Span::from(text.clone()).style(if *at_cap {
            Style::new().fg(c(RED)).bold()
        } else {
            Style::new()
        })));
    }
    frame.render_widget(Paragraph::new(out), area);
}

/// One row per repo over 7d, `all` first; `▌` marks the focus `tab` moves.
fn render_floor_repos(
    frame: &mut Frame,
    area: Rect,
    floor: &FloorState,
    head_style: Style,
    label_style: Style,
) {
    let row = |mark: &str,
               name: &str,
               closed: &str,
               open: &str,
               needs: &str,
               esc: &str,
               first: &str,
               cost: &str| {
        format!(
            "{mark}{:<16}{:>7}{:>6}{:>10}{:>7}{:>11}{:>9}",
            truncate(name, 15),
            closed,
            open,
            needs,
            esc,
            first,
            cost
        )
    };
    let mut out = vec![Line::from(
        Span::from(row(
            "  ",
            "repo · 7d",
            "closed",
            "open",
            "needs you",
            "esc",
            "first-pass",
            "cost",
        ))
        .style(head_style),
    )];
    let room = (area.height as usize).saturating_sub(1);
    let all = floor.d7.as_ref().filter(|_| floor.cursor == 0);
    let all_row = row(
        if floor.cursor == 0 { "▌ " } else { "  " },
        "all",
        &all.map_or("–".to_string(), |m| m.tasks.closed.to_string()),
        &all.map_or("–".to_string(), |m| m.tasks.open.to_string()),
        &all.map_or("–".to_string(), |m| m.tasks.waiting_on_you.to_string()),
        &all.map_or("–".to_string(), |m| fmt_pct(m.escalations.rate)),
        &all.map_or("–".to_string(), |m| fmt_pct(m.first_pass_rate.verifying)),
        &all.map_or("–".to_string(), |m| fmt_usd(Some(m.cost.total_usd))),
    );
    out.push(Line::from(Span::from(all_row).style(
        if floor.cursor == 0 {
            Style::new().fg(c(ACCENT)).bold()
        } else {
            label_style
        },
    )));
    for (i, r) in floor.repos.iter().enumerate().take(room.saturating_sub(1)) {
        let focused = floor.cursor == i + 1;
        let text = row(
            if focused { "▌ " } else { "  " },
            r.name(),
            &r.tasks.closed.to_string(),
            &r.tasks.open.to_string(),
            &r.tasks.waiting_on_you.to_string(),
            &fmt_pct(r.escalation_rate),
            &fmt_pct(r.first_pass_verifying),
            &fmt_usd(Some(r.cost_usd)),
        );
        out.push(Line::from(Span::from(text).style(if focused {
            Style::new().fg(c(ACCENT)).bold()
        } else {
            Style::new()
        })));
    }
    // Repositories the machine knows that have no task numbers yet: a row each, so tab reaches them.
    let only = floor.health_only();
    for (i, h) in only
        .iter()
        .enumerate()
        .take(room.saturating_sub(1 + floor.repos.len()))
    {
        let focused = floor.cursor == floor.repos.len() + i + 1;
        let text = row(
            if focused { "▌ " } else { "  " },
            &crate::model::plain(h.name(), 15),
            "–",
            "–",
            "–",
            "–",
            "–",
            "–",
        );
        out.push(Line::from(Span::from(text).style(if focused {
            Style::new().fg(c(ACCENT)).bold()
        } else {
            Style::new()
        })));
    }
    // Under the table: each repository's image and graph, and what failed.
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    for h in &floor.health {
        if out.len() + 3 > area.height as usize {
            break;
        }
        out.push(Line::from(
            Span::from(format!(
                "  {:<16}{}",
                truncate(h.name(), 15),
                h.image_line(now)
            ))
            .style(label_style),
        ));
        out.push(Line::from(
            Span::from(format!("  {:<16}{}", "", h.graph_line(now))).style(label_style),
        ));
        if let Some(pending) = h.pending_line() {
            out.push(Line::from(
                Span::from(format!("  {:<16}{}", "", pending))
                    .style(Style::new().fg(c(ACCENT)).bold()),
            ));
        }
    }
    frame.render_widget(Paragraph::new(out), area);
}

fn render_actions(frame: &mut Frame, app: &App, cursor: usize) {
    let title = app.selected_task().map_or(" Actions ".to_string(), |t| {
        format!(" #{} {} ", t.short_id(), t.title)
    });
    render_menu(
        frame,
        title,
        Vec::new(),
        &keys::menu(app, Scope::Board),
        cursor,
        56,
    );
}

/// The `:` prompt's completions, over the footer: up to six commands the text is a prefix of,
/// each with its label; the picked one (tab) bright.
fn render_completions(frame: &mut Frame, text: &str, pick: Option<usize>) {
    const SHOWN: usize = 6;
    let matches = keys::completions(text);
    if matches.is_empty() || (matches.len() == 1 && matches[0].0 == text) {
        return;
    }
    let shown: Vec<&(&str, &keys::Binding)> = matches.iter().take(SHOWN).collect();
    let name_width = shown
        .iter()
        .map(|(n, _)| n.chars().count())
        .max()
        .unwrap_or(0)
        + 2;
    let longest = shown
        .iter()
        .map(|(_, b)| name_width + b.label.chars().count())
        .max()
        .unwrap_or(20);
    let more = matches.len() > SHOWN;
    let height = shown.len() as u16 + u16::from(more);
    let frame_area = frame.area();
    let width = (longest as u16 + 6).min(frame_area.width);
    let area = Rect::new(
        frame_area.x,
        frame_area.bottom().saturating_sub(1 + height),
        width,
        height.min(frame_area.height.saturating_sub(1)),
    );
    frame.render_widget(Clear, area);
    let mut lines: Vec<Line> = shown
        .iter()
        .enumerate()
        .map(|(i, (name, b))| {
            let picked = pick == Some(i);
            let style = if picked {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            Line::from(vec![
                Span::from(if picked { " ▌ :" } else { "   :" }).fg(c(ACCENT)),
                Span::from(format!("{name:<name_width$}")).style(style),
                Span::from(b.label).fg(c(SUBTEXT0)),
            ])
        })
        .collect();
    if more {
        lines.push(Line::from(
            Span::from(format!("    … {} more", matches.len() - SHOWN)).fg(c(SUBTEXT0)),
        ));
    }
    frame.render_widget(
        Paragraph::new(lines).style(Style::new().bg(c(SURFACE0))),
        area,
    );
}

fn render_repo_picker(frame: &mut Frame, title: &str, query: &str, all: &[String], cursor: usize) {
    const VISIBLE_ROWS: usize = 10;
    let area = centered(frame.area(), 90, VISIBLE_ROWS as u16 + 6);
    frame.render_widget(Clear, area);

    let matches = App::matching_repos(all, query);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(format!(" {title} ")).bold());

    let mut lines = vec![
        Line::from(vec![
            Span::from(" search: ").fg(c(ACCENT)).bold(),
            Span::from(format!("{query}▏")),
        ]),
        Line::default(),
    ];
    if matches.is_empty() {
        lines.push(Line::from(Span::from("  no matches").fg(c(SUBTEXT0))));
    } else {
        // A window of rows around the cursor, so a long list still shows the selection.
        let start = cursor
            .saturating_sub(VISIBLE_ROWS / 2)
            .min(matches.len().saturating_sub(VISIBLE_ROWS));
        for (i, repo) in matches.iter().enumerate().skip(start).take(VISIBLE_ROWS) {
            let selected = i == cursor;
            let style = if selected {
                Style::new().fg(c(ACCENT)).bold()
            } else {
                Style::new()
            };
            lines.push(Line::from(vec![
                Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
                Span::from(*repo).style(style),
            ]));
        }
        if matches.len() > VISIBLE_ROWS {
            lines.push(Line::from(
                Span::from(format!("  … {} of {} repos", cursor + 1, matches.len()))
                    .fg(c(SUBTEXT0)),
            ));
        }
    }
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `u`'s picker: the plan's criteria with no scenario, one row each with a tick, the cursor's row in the accent colour. The box says
/// what the approval does, since it records the excuse on the gate.
fn render_coverage_picker(frame: &mut Frame, task: &Task, choice: &crate::app::CoverageChoice) {
    const VISIBLE_ROWS: usize = 10;
    let width = 90.min(frame.area().width.saturating_sub(2));
    let room = usize::from(width).saturating_sub(12).max(8);
    let rows = choice.gaps.len().min(VISIBLE_ROWS) as u16;
    let area = centered(frame.area(), width, rows + 7);
    frame.render_widget(Clear, area);
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(
            Line::from(format!(
                " untestable? #{} {} ",
                task.short_id(),
                crate::model::plain(&task.title, 400)
            ))
            .bold(),
        );
    let mut lines = vec![
        Line::from(
            Span::from(text::ellipsis(
                "No scenario names these. Tick only what no test can prove; else esc, r sends back.",
                room + 8,
            ))
            .fg(c(SUBTEXT0)),
        ),
        Line::default(),
    ];
    let start = choice
        .cursor
        .saturating_sub(VISIBLE_ROWS / 2)
        .min(choice.gaps.len().saturating_sub(VISIBLE_ROWS));
    for (i, (id, text)) in choice
        .gaps
        .iter()
        .enumerate()
        .skip(start)
        .take(VISIBLE_ROWS)
    {
        let selected = i == choice.cursor;
        let style = if selected {
            Style::new().fg(c(ACCENT)).bold()
        } else {
            Style::new()
        };
        let tick = if choice.picked[i] { "[x]" } else { "[ ]" };
        let label = format!("{id:<4}{}", crate::model::plain(text, 400));
        lines.push(Line::from(vec![
            Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
            Span::from(format!("{tick} ")).style(style),
            Span::from(text::ellipsis(&label, room)).style(style),
        ]));
    }
    if choice.gaps.len() > VISIBLE_ROWS {
        lines.push(Line::from(
            Span::from(format!(
                "  … {} of {} criteria",
                choice.cursor + 1,
                choice.gaps.len()
            ))
            .fg(c(SUBTEXT0)),
        ));
    }
    lines.push(Line::default());
    lines.push(Line::from(
        Span::from(format!(
            "{} ticked · enter approves and flags them as excused",
            choice.picked.iter().filter(|on| **on).count()
        ))
        .fg(c(SUBTEXT0)),
    ));
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// `J`'s prompt: the query, then `+ create an issue from this ticket` and one row per hit as
/// `PLAT-123  In Progress  summary`, the cursor's row in the accent colour.
fn render_jira_link(
    frame: &mut Frame,
    task: &Task,
    query: &str,
    hits: &[JiraIssueHit],
    cursor: usize,
) {
    const VISIBLE_ROWS: usize = 10;
    let width = 90.min(frame.area().width.saturating_sub(2));
    let area = centered(frame.area(), width, VISIBLE_ROWS as u16 + 7);
    frame.render_widget(Clear, area);

    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(
            Line::from(format!(
                " Jira issue for #{} {} ",
                task.short_id(),
                task.title
            ))
            .bold(),
        );
    let row_style = |selected: bool| {
        if selected {
            Style::new().fg(c(ACCENT)).bold()
        } else {
            Style::new()
        }
    };
    let mut lines = vec![
        Line::from(vec![
            Span::from(" search: ").fg(c(ACCENT)).bold(),
            Span::from(format!("{query}▏")),
        ]),
        Line::default(),
        Line::from(vec![
            Span::from(if cursor == 0 { "▌ " } else { "  " }).fg(c(ACCENT)),
            Span::from("+ create an issue from this ticket (ctrl+n)").style(row_style(cursor == 0)),
        ]),
    ];
    if hits.is_empty() {
        let hint = if query.trim().chars().count() < 3 {
            "type a key or three letters to search"
        } else {
            "no matches"
        };
        lines.push(Line::from(Span::from(format!("  {hint}")).fg(c(SUBTEXT0))));
    }
    let room = usize::from(width)
        .saturating_sub(6 + 11 + 2 + 14 + 2)
        .max(8);
    let start = cursor
        .saturating_sub(VISIBLE_ROWS / 2)
        .min(hits.len().saturating_sub(VISIBLE_ROWS));
    for (i, hit) in hits.iter().enumerate().skip(start).take(VISIBLE_ROWS) {
        let selected = i + 1 == cursor;
        lines.push(Line::from(vec![
            Span::from(if selected { "▌ " } else { "  " }).fg(c(ACCENT)),
            Span::from(format!("{:<11}", truncate(&hit.key, 11))).style(row_style(selected)),
            Span::from(format!(
                "{:<14}",
                truncate(hit.status.as_deref().unwrap_or("–"), 14)
            ))
            .fg(c(SUBTEXT0)),
            Span::from(truncate(&hit.summary, room)).style(row_style(selected)),
        ]));
    }
    if hits.len() > VISIBLE_ROWS {
        lines.push(Line::from(
            Span::from(format!("  … {} of {} issues", cursor.max(1), hits.len())).fg(c(SUBTEXT0)),
        ));
    }
    frame.render_widget(Paragraph::new(lines).block(block), area);
}

/// A frame this wide or wider lays the sheet out in two columns of groups.
const HELP_WIDE_FROM: u16 = 100;
const HELP_COLUMN_GAP: usize = 3;

/// One laid-out line of the sheet: its spans and, for a key row, which runnable row it is.
struct HelpLine {
    spans: Vec<Span<'static>>,
    row: Option<usize>,
}

/// The `?` sheet: the registry's keys for the sheet's scope, the bright ones as `key  label`,
/// the dim ones as `key  (reason)`, dense groups folded to a strip unless `long`, two columns
/// from `HELP_WIDE_FROM`. The layer under a popup folds to one line at the bottom. Scrolls to
/// keep the cursor's row in view and records how far it can scroll.
fn render_help(frame: &mut Frame, app: &App) {
    let Mode::Help {
        scope,
        long,
        query,
        cursor,
    } = &app.mode
    else {
        return;
    };
    let (scope, long, cursor) = (*scope, *long, *cursor);
    let frame_area = frame.area();
    let wide = frame_area.width >= HELP_WIDE_FROM && query.is_none();
    let box_width = frame_area.width.min(if wide { 150 } else { 84 });
    // Two border cells and two padding cells on each side.
    let inner_width = usize::from(box_width.saturating_sub(6));
    let sections = keys::help_sections(app, scope, long, query.as_deref());
    let mut lines = help_layout(&sections, inner_width, wide);
    if let Some(query) = query {
        lines.insert(
            0,
            HelpLine {
                spans: vec![
                    Span::from(" / ").fg(c(BASE)).bg(c(ACCENT)).bold(),
                    Span::from(format!(" {query}▏")),
                ],
                row: None,
            },
        );
        lines.insert(
            1,
            HelpLine {
                spans: Vec::new(),
                row: None,
            },
        );
    } else {
        lines.insert(
            0,
            HelpLine {
                spans: vec![Span::from("/ search").fg(c(SUBTEXT0))],
                row: None,
            },
        );
        lines.insert(
            1,
            HelpLine {
                spans: Vec::new(),
                row: None,
            },
        );
    }
    if let Some(under) = keys::help_under_line(app, scope) {
        lines.push(HelpLine {
            spans: Vec::new(),
            row: None,
        });
        lines.push(HelpLine {
            spans: vec![Span::from(truncate(&under, inner_width)).fg(c(SUBTEXT0))],
            row: None,
        });
    }
    let total = lines.len();
    let runnable = lines.iter().filter(|l| l.row.is_some()).count();

    let height = u16::try_from(total + 2)
        .unwrap_or(u16::MAX)
        .min(frame_area.height);
    let area = centered(frame_area, box_width, height);
    frame.render_widget(Clear, area);

    let viewport = usize::from(height.saturating_sub(2));
    let max = total.saturating_sub(viewport);
    // The cursor's line stays in view; otherwise the scroll is where the keys left it.
    let mut start = usize::from(app.help_scroll.get()).min(max);
    if cursor == 0 {
        start = 0;
    } else if let Some(at) = lines.iter().position(|l| l.row == Some(cursor)) {
        if at < start {
            start = at;
        } else if viewport > 0 && at >= start + viewport {
            start = at + 1 - viewport;
        }
    }
    app.help_scroll
        .set(u16::try_from(start).unwrap_or(u16::MAX));
    app.help_max.set(u16::try_from(max).unwrap_or(u16::MAX));
    app.help_viewport
        .set(u16::try_from(viewport).unwrap_or(u16::MAX));

    let seen = (start + viewport).min(total);
    let bottom = format!(
        " enter runs · esc closes · ? {} · {seen}/{total} ",
        if long { "short form" } else { "long form" }
    );
    let block = Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(c(ACCENT)))
        .padding(Padding::horizontal(2))
        .title(Line::from(keys::help_title(app, scope)).bold())
        .title_bottom(Line::from(bottom).fg(c(SUBTEXT0)));
    let visible: Vec<Line> = lines
        .into_iter()
        .skip(start)
        .take(viewport)
        .map(|l| {
            let line = Line::from(l.spans);
            if l.row == Some(cursor) && runnable > 0 {
                line.style(selection_style())
            } else {
                line
            }
        })
        .collect();
    frame.render_widget(Paragraph::new(visible).block(block), area);
}

/// The sections stacked, or split over two columns at the group boundary that balances them.
fn help_layout(sections: &[Vec<HelpRow>], inner_width: usize, two_columns: bool) -> Vec<HelpLine> {
    let mut row = 0;
    if !two_columns || sections.len() < 2 {
        let rendered: Vec<Vec<HelpLine>> = sections
            .iter()
            .map(|s| help_section_lines(s, inner_width, &mut row))
            .collect();
        return join_help_sections(rendered);
    }
    let col = inner_width.saturating_sub(HELP_COLUMN_GAP) / 2;
    let rendered: Vec<Vec<HelpLine>> = sections
        .iter()
        .map(|s| help_section_lines(s, col, &mut row))
        .collect();
    let height = |part: &[Vec<HelpLine>]| {
        part.iter().map(Vec::len).sum::<usize>() + part.len().saturating_sub(1)
    };
    let split = (1..rendered.len())
        .min_by_key(|k| height(&rendered[..*k]).max(height(&rendered[*k..])))
        .unwrap_or(1);
    let mut rendered = rendered.into_iter();
    let left: Vec<Vec<HelpLine>> = rendered.by_ref().take(split).collect();
    let right: Vec<Vec<HelpLine>> = rendered.collect();
    let left = join_help_sections(left);
    let right = join_help_sections(right);
    let mut left = left.into_iter();
    let mut right = right.into_iter();
    let mut out = Vec::new();
    loop {
        let (l, r) = (left.next(), right.next());
        if l.is_none() && r.is_none() {
            break;
        }
        let mut spans = Vec::new();
        let mut row = None;
        let mut used = 0;
        if let Some(l) = l {
            used = l.spans.iter().map(Span::width).sum::<usize>();
            spans.extend(l.spans);
            row = l.row;
        }
        if let Some(r) = r {
            spans.push(Span::raw(
                " ".repeat(col.saturating_sub(used) + HELP_COLUMN_GAP),
            ));
            spans.extend(r.spans);
            // A line holding two key rows answers to the left one; the right one is reached
            // through its own line in the cursor order (left column first).
            row = row.or(r.row);
        }
        out.push(HelpLine { spans, row });
    }
    out
}

fn join_help_sections(sections: Vec<Vec<HelpLine>>) -> Vec<HelpLine> {
    let mut out = Vec::new();
    for (i, lines) in sections.into_iter().enumerate() {
        if i > 0 {
            out.push(HelpLine {
                spans: Vec::new(),
                row: None,
            });
        }
        out.extend(lines);
    }
    out
}

/// One group: its heading, then `key  label` rows (dim `key  (reason)` for an off key, `in
/// Pulls` after a search hit from another view), or its strip. `row` numbers the key rows.
fn help_section_lines(section: &[HelpRow], width: usize, row: &mut usize) -> Vec<HelpLine> {
    let key_width = section
        .iter()
        .filter_map(|r| match r {
            HelpRow::Key { binding, .. } => Some(binding.keys.chars().count()),
            _ => None,
        })
        .max()
        .unwrap_or(0)
        + 2;
    let mut lines = Vec::new();
    for item in section {
        match item {
            HelpRow::Heading(heading) => lines.push(HelpLine {
                spans: vec![Span::from(*heading).fg(c(SUBTEXT0)).bold()],
                row: None,
            }),
            HelpRow::Strip(strip) => lines.push(HelpLine {
                spans: vec![Span::from(truncate(strip, width)).fg(c(ACCENT)).bold()],
                row: None,
            }),
            HelpRow::Key {
                binding,
                avail,
                foreign,
            } => {
                let room = width.saturating_sub(key_width).max(1);
                let (key, text) = match avail {
                    Avail::Off(why) => (
                        Span::from(format!("{:<key_width$}", binding.keys)).fg(c(MUTED)),
                        Span::from(truncate(&format!("({why})"), room)).fg(c(MUTED)),
                    ),
                    _ => (
                        Span::from(format!("{:<key_width$}", binding.keys))
                            .fg(c(ACCENT))
                            .bold(),
                        Span::from(truncate(binding.label, room)),
                    ),
                };
                let mut spans = vec![key, text];
                if *foreign {
                    spans
                        .push(Span::from(format!("  in {}", binding.scope.name())).fg(c(SUBTEXT0)));
                }
                lines.push(HelpLine {
                    spans,
                    row: Some(*row),
                });
                *row += 1;
            }
        }
    }
    lines
}

/// A `width` x `height` rectangle centred in `area`.
pub(crate) fn centered(area: Rect, width: u16, height: u16) -> Rect {
    let [_, middle, _] = Layout::vertical([
        Constraint::Length(area.height.saturating_sub(height) / 2),
        Constraint::Length(height),
        Constraint::Min(0),
    ])
    .areas(area);
    let [_, center, _] = Layout::horizontal([
        Constraint::Length(area.width.saturating_sub(width) / 2),
        Constraint::Length(width),
        Constraint::Min(0),
    ])
    .areas(middle);
    center
}

#[cfg(test)]
mod tests {
    use ratatui::{Terminal, backend::TestBackend};

    use super::*;

    fn find(text: &str, needle: &str) -> Option<(usize, usize)> {
        text.lines()
            .enumerate()
            .find_map(|(row, line)| line.find(needle).map(|col| (row, col)))
    }

    pub(super) fn floor() -> FloorState {
        let json = r#"{"since":"2026-10-16T00:00:00.000Z","until":"2026-10-23T00:00:00.000Z",
          "tasks":{"created":9,"closed":6,"open":3,"waitingOnYou":1,"running":1,"queued":0},
          "cycleTimeMs":{"task":{"median":5400000,"p90":null},"perStage":{
            "verifying":{"median":90000,"p90":120000,"runs":7},
            "implementing":{"median":null,"p90":null,"runs":0}}},
          "firstPassRate":{"verifying":0.83,"ci_watch":null,"implementing":0.5},
          "escalations":{"rate":0.25,"topReasons":[{"reason":"a very long escalation reason that cannot fit","count":2}]},
          "retries":{"perTask":{"median":1,"p90":3},"byLoop":{"verify":2,"e2e":0,"ci":1}},
          "cost":{"totalUsd":12.5,"perTaskUsd":{"median":1.234,"p90":null},"byStage":{"verifying":2.5,"shipping":0.4}},
          "queue":{"depth":2,"slots":{"max":4,"active":1},"utilisation":null},
          "gates":{"withinSla":0.75,"answered":8,"waitMs":{"awaiting_approval":{"median":1800000,"p90":5400000},"awaiting_ship":{"median":null,"p90":null}}}}"#;
        let m: Metrics = serde_json::from_str(json).unwrap();
        FloorState {
            d7: Some(m.clone()),
            d30: Some(m),
            ..FloorState::default()
        }
    }

    fn repos() -> Vec<crate::model::RepoMetrics> {
        serde_json::from_str(
            r#"[{"repo":"/r/alpha","tasks":{"created":4,"closed":3,"open":1,"waitingOnYou":1,"running":0,"queued":0},
                 "escalationRate":0.6,"firstPassVerifying":0.5,"costUsd":9.5},
                {"repo":"/r/beta","tasks":{"created":5,"closed":3,"open":2,"waitingOnYou":0,"running":1,"queued":0},
                 "escalationRate":0,"firstPassVerifying":1,"costUsd":3},
                {"repo":null,"tasks":{"created":0,"closed":0,"open":0,"waitingOnYou":0,"running":0,"queued":0},
                 "escalationRate":null,"firstPassVerifying":null,"costUsd":0}]"#,
        )
        .unwrap()
    }

    #[test]
    fn floor_shows_each_repository_s_image_and_graph_and_what_failed_without_control_characters() {
        let mut state = floor();
        state.repos = repos();
        state.health = serde_json::from_str(
            r#"[{"repo":"/r/alpha","image":{"inUse":"hardness-runner-alpha:1","base":"python:3.13-slim","builtAt":null,"lastFailure":"step 3\u001b[31m failed\nreally"},
                 "graph":{"on":true,"commit":"abcdef0123456789","behind":7,"graphify":"0.9.34","builtAt":null,"building":true,"lastFailure":"exit code 1"}},
                {"repo":"/r/beta","image":{"inUse":"hardness-runner:dev","base":null,"builtAt":null,"lastFailure":null},
                 "graph":{"on":false,"commit":null,"behind":null,"graphify":null,"builtAt":null,"building":false,"lastFailure":null}}]"#,
        )
        .unwrap();
        let text = render(160, 40, &state);
        assert!(
            text.contains("image: own on python:3.13-slim (hardness-runner-alpha:1)"),
            "{text}"
        );
        assert!(
            text.contains(
                "graph: abcdef0 · 7 behind · graphify 0.9.34 · building · failed: exit code 1"
            ),
            "{text}"
        );
        assert!(
            text.contains("image: machine's") && text.contains("graph: off"),
            "{text}"
        );
        assert!(
            text.contains("build failed: step 3 [31m failed really"),
            "{text}"
        );
        assert!(!text.contains('\u{1b}'), "{text}");
    }

    #[test]
    fn floor_shows_a_base_waiting_for_approval_on_its_own_line_with_the_key() {
        let mut state = floor();
        state.repos = repos();
        state.health = serde_json::from_str(
            r#"[{"repo":"/r/alpha","image":{"inUse":"hardness-runner:dev","base":null,"builtAt":null,"lastFailure":null,"pendingBase":"attacker/x:1"},
                 "graph":{"on":false,"commit":null,"behind":null,"graphify":null,"builtAt":null,"building":false,"lastFailure":null}}]"#,
        )
        .unwrap();
        let text = render(160, 40, &state);
        assert!(
            text.lines()
                .any(|l| l.contains("base waiting for you: attacker/x:1")
                    && l.contains("A approves")),
            "{text}"
        );
    }

    #[test]
    fn floor_shows_a_dockerfile_waiting_for_approval_with_its_short_sha_and_that_its_build_has_network()
     {
        for (changed, said) in [
            (false, "Dockerfile waiting for you"),
            (true, "Dockerfile changed since you approved"),
        ] {
            let mut state = floor();
            state.repos = repos();
            state.health = serde_json::from_str(&format!(
                r#"[{{"repo":"/r/alpha","image":{{"inUse":"hardness-runner:dev","base":null,"builtAt":null,"lastFailure":null,"pendingBase":null,
                     "pendingDockerfile":{{"path":".devcontainer/Dockerfile","key":"dockerfile=sha256:{}","changed":{changed}}}}},
                     "graph":{{"on":false,"commit":null,"behind":null,"graphify":null,"builtAt":null,"building":false,"lastFailure":null}}}}]"#,
                "ab".repeat(32)
            ))
            .unwrap();
            let text = render(160, 40, &state);
            assert!(
                text.lines().any(|l| l.contains(said)
                    && l.contains(".devcontainer/Dockerfile sha256:abababababab")
                    && l.contains("A approves")
                    && l.contains("network")),
                "{text}"
            );
        }
    }

    #[test]
    fn floor_shows_the_health_of_a_repository_that_has_no_task_numbers_yet() {
        let mut state = floor();
        state.health = serde_json::from_str(
            r#"[{"repo":"/r/fresh","image":{"inUse":"hardness-runner:dev","base":null,"builtAt":null,"lastFailure":null,"pendingBase":"python:3.13-slim"},
                 "graph":{"on":true,"commit":null,"behind":null,"graphify":null,"builtAt":null,"building":true,"lastFailure":null}}]"#,
        )
        .unwrap();
        assert!(state.repos.is_empty());
        let text = render(160, 40, &state);
        assert!(
            text.lines().any(|l| l.contains("fresh") && l.contains("–")),
            "{text}"
        );
        assert!(
            text.contains("base waiting for you: python:3.13-slim"),
            "{text}"
        );
        state.cursor = 1;
        let text = render(160, 40, &state);
        assert!(
            text.contains("▌ fresh") && text.contains("Floor · fresh ·"),
            "{text}"
        );
    }

    #[test]
    fn floor_lists_every_repo_with_its_own_numbers_and_marks_the_focused_one() {
        let mut state = floor();
        state.repos = repos();
        let text = render(140, 36, &state);
        assert!(text.contains("repo"), "{text}");
        let alpha = text
            .lines()
            .find(|l| l.contains("alpha"))
            .unwrap_or_default()
            .to_string();
        assert!(
            alpha.contains("3")
                && alpha.contains("60%")
                && alpha.contains("50%")
                && alpha.contains("$9.50"),
            "{alpha}"
        );
        assert!(text.lines().any(|l| l.contains("(none)")), "{text}");
        assert!(text.contains("▌ all"), "{text}");

        state.cursor = 1;
        let text = render(140, 36, &state);
        assert!(text.contains("▌ alpha"), "{text}");
        assert!(text.contains("Floor · alpha ·"), "{text}");
    }

    #[test]
    fn floor_tables_cost_per_engine_with_the_month_against_its_cap_or_says_the_machine_does_not_report_engines()
     {
        let mut state = floor();
        let text = render(140, 40, &state);
        assert!(
            text.contains("the machine does not report engines"),
            "{text}"
        );

        state.by_engine = serde_json::from_str(
            r#"[{"engine":"claude:opus","stageRuns":12,"firstPassRate":0.75,"escalations":1,"rateLimited":2,"meanTurns":14.5,"meanDurationMs":90000,"costUsd":4.2},
                {"engine":null,"stageRuns":3,"firstPassRate":null,"escalations":0,"rateLimited":0,"meanTurns":null,"meanDurationMs":null,"costUsd":0}]"#,
        )
        .unwrap();
        state.engines = serde_json::from_str(
            r#"[{"id":"claude:opus","available":true,"spentThisMonthUsd":6,"budgetUsd":null},
                {"id":"openai:sol","available":false,"spentThisMonthUsd":20,"budgetUsd":20},
                {"id":"claude:haiku","available":true,"spentThisMonthUsd":0,"budgetUsd":null}]"#,
        )
        .unwrap();
        let text = render(140, 40, &state);
        assert!(!text.contains("does not report engines"), "{text}");
        let opus = text
            .lines()
            .find(|l| l.contains("claude:opus"))
            .unwrap_or_default()
            .to_string();
        for cell in ["12", "75%", "14.5", "$4.20", "$6.00 / no cap"] {
            assert!(opus.contains(cell), "{cell}: {opus}");
        }
        assert!(
            text.lines()
                .any(|l| l.contains("(none)") && l.contains('3')),
            "{text}"
        );
        let sol = text
            .lines()
            .find(|l| l.contains("openai:sol"))
            .unwrap_or_default()
            .to_string();
        assert!(
            sol.contains("$20.00 / $20.00"),
            "an engine with spend but no runs this week still shows its month: {sol}"
        );
        assert!(
            !text.contains("claude:haiku"),
            "nothing spent, no cap, no runs: left out"
        );

        let mut terminal = Terminal::new(TestBackend::new(140, 40)).unwrap();
        terminal
            .draw(|f| render_floor(f, f.area(), &state))
            .unwrap();
        let buffer = terminal.backend().buffer().clone();
        let row = (0..40)
            .find(|&y| {
                (0..140)
                    .map(|x| buffer[(x, y)].symbol())
                    .collect::<String>()
                    .contains("openai:sol")
            })
            .unwrap();
        let col = (0..140)
            .find(|&x| buffer[(x, row)].symbol() == "o")
            .unwrap();
        assert_eq!(
            buffer[(col, row)].fg,
            c(RED),
            "at its cap: the row reads red"
        );
    }

    fn render(width: u16, height: u16, floor: &FloorState) -> String {
        let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
        terminal.draw(|f| render_floor(f, f.area(), floor)).unwrap();
        let buffer = terminal.backend().buffer().clone();
        (0..height)
            .map(|y| {
                (0..width)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    #[test]
    fn an_escalated_ticket_says_a_retries_it() {
        assert_eq!(
            continues_line("escalated", "implementing"),
            "Continues at: implementing · a retries it (add guidance if you like)"
        );
        assert_eq!(
            continues_line("paused_rate_limit", "verifying"),
            "Continues at: verifying"
        );
    }

    #[test]
    fn a_stop_the_machine_answered_and_a_retry_read_in_words_in_the_activity() {
        let event = |kind: &str, payload: serde_json::Value| TaskEvent {
            task_id: "t1".into(),
            kind: kind.into(),
            payload,
            at: "2026-11-03T10:11:12.000Z".into(),
            names: vec![],
        };
        assert_eq!(
            describe(&event(
                "gate.auto_answered",
                serde_json::json!({"attempt": 2, "of": 3, "suggestion": "run it again\u{1b}[31m", "signature": "s"})
            )),
            "10:11:12  answered by Luna (2nd time): run it again"
        );
        assert_eq!(
            describe(&event(
                "gate.auto_answered",
                serde_json::json!({"attempt": 1, "of": 3})
            )),
            "10:11:12  answered by Luna"
        );
        assert_eq!(
            describe(&event(
                "stage.retry",
                serde_json::json!({"cause": "install failed", "attempt": 2})
            )),
            "10:11:12  retry #2: install failed"
        );
    }

    #[test]
    fn a_stage_note_reads_as_its_own_words_in_the_activity() {
        let event = TaskEvent {
            task_id: "t1".into(),
            kind: "stage.note".into(),
            payload: serde_json::json!({"stage": "triage", "note": "waiting for the Codex login"}),
            at: "2026-11-03T10:11:12.000Z".into(),
            names: vec![],
        };
        assert_eq!(
            describe(&event),
            "10:11:12  triage: waiting for the Codex login"
        );
    }

    #[test]
    fn a_refused_connection_reads_as_host_port_step_and_how_it_was_asked_with_its_count_and_no_control_characters()
     {
        let at = "2026-11-03T10:11:12.000Z".to_string();
        let one = TaskEvent {
            task_id: "t1".into(),
            kind: "sandbox.egress_blocked".into(),
            payload: serde_json::json!({"step": "check", "host": "evil.example.com", "port": 443, "via": "connect", "reason": "not_listed", "count": 1}),
            at: at.clone(),
            names: vec![],
        };
        assert_eq!(
            describe(&one),
            "10:11:12  blocked: evil.example.com:443 (check, connect)"
        );
        let many = TaskEvent {
            payload: serde_json::json!({"step": "stage", "host": "a.b\u{1b}[31m.example", "port": 53, "via": "dns", "reason": "not_listed", "count": 12}),
            ..one.clone()
        };
        let text = describe(&many);
        assert_eq!(
            text,
            "10:11:12  blocked: a.b [31m.example:53 (stage, dns) x12"
        );
        let more = TaskEvent {
            payload: serde_json::json!({"step": "stage", "more": 5}),
            ..one
        };
        assert_eq!(describe(&more), "10:11:12  blocked: 5 more (stage)");
    }

    #[test]
    fn an_event_with_a_diagram_name_shows_the_first_name_and_one_without_is_unchanged() {
        let named: TaskEvent = serde_json::from_str(
            r#"{"id":"1","taskId":"t1","kind":"task.shipped","payload":{},"at":"2026-11-03T10:11:12.000Z","names":["ship.merged","card.closed"]}"#,
        )
        .unwrap();
        assert_eq!(describe(&named), "10:11:12  ship.merged · task.shipped");
        let old: TaskEvent = serde_json::from_str(r#"{"id":"1","taskId":"t1","kind":"task.created","payload":{},"at":"2026-11-03T10:11:12.000Z"}"#).unwrap();
        assert!(old.names.is_empty());
        assert_eq!(describe(&old), "10:11:12  created");
    }

    #[test]
    fn a_card_above_the_spend_p90_carries_a_dim_dollar_the_others_do_not() {
        const CARD_TASK: &str = r#"{"id":"abcdef123456","title":"Login page","description":"","criteria":[],
            "repoPath":"/r/app","branch":null,"worktreePath":null,"state":"draft","column":"Intake",
            "waitingOnYou":false,"running":false,"queued":false,
            "retries":{"verify":0,"e2e":0,"ci":0,"total":0},"resumeTo":null,"reason":null,
            "createdAt":"2026-10-22T23:24:22.089Z","updatedAt":"2026-10-22T23:24:22.089Z"}"#;
        let mut app = App::new(crate::testkit::dead_machine());
        for (i, spent) in [0.1, 0.2, 0.3, 5.0].into_iter().enumerate() {
            let mut task: Task =
                serde_json::from_str(&CARD_TASK.replace("Login page", &format!("Ticket {i}")))
                    .unwrap();
            task.spent_usd = Some(spent);
            app.tasks.push(task);
        }
        let mut terminal = Terminal::new(TestBackend::new(240, 30)).unwrap();
        terminal.draw(|f| render_board(f, f.area(), &app)).unwrap();
        let buffer = terminal.backend().buffer().clone();
        let text: String = (0..30)
            .map(|y| {
                (0..240)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n");
        let (row3, _) = find(&text, "Ticket 3").expect("the expensive ticket");
        let (row0, _) = find(&text, "Ticket 0").expect("a cheap ticket");
        let status_line = |row: usize| text.lines().nth(row + 2).unwrap_or("").to_string();
        assert!(
            status_line(row3).contains('$'),
            "the expensive card is marked: {text}"
        );
        assert!(
            !status_line(row0).contains('$'),
            "a cheap card is not: {text}"
        );
    }

    #[test]
    fn a_card_leads_with_its_title_and_names_its_repo_on_the_second_line() {
        const TASK: &str = r#"{"id":"abcdef123456","title":"Login page","description":"","criteria":[],
            "repoPath":"/Developer/projects/luna-tui","branch":null,"worktreePath":null,"state":"draft","column":"Intake",
            "waitingOnYou":false,"running":false,"queued":false,
            "retries":{"verify":0,"e2e":0,"ci":0,"total":0},"resumeTo":null,"reason":null,
            "createdAt":"2026-10-22T23:24:22.089Z","updatedAt":"2026-10-22T23:24:22.089Z"}"#;
        let task: Task = serde_json::from_str(TASK).unwrap();
        let lines: Vec<String> = card_lines(&task, None, false, false, Density::Cozy, 40)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert_eq!(
            lines[0], "▌Login page",
            "a repo bar, then the title, nothing else in the way"
        );
        assert_eq!(lines[1], "  #abcdef12 · luna-tui");
        assert!(lines[2].contains("○ intake · "), "{}", lines[2]);
        assert_eq!(lines.len(), 3);
        let mut bare = task.clone();
        bare.repo_path = None;
        let lines: Vec<String> = card_lines(&bare, None, false, false, Density::Cozy, 40)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert_eq!(lines[0], "Login page");
        assert_eq!(lines[1], "  #abcdef12");
        assert!(lines[2].contains("no repo"), "{}", lines[2]);
        let compact: Vec<String> = card_lines(&task, None, true, false, Density::Compact, 24)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert_eq!(compact.len(), 1);
        assert!(compact[0].starts_with("◆ ○ Login page "), "{}", compact[0]);
        let long: Vec<String> = card_lines(&task, None, false, false, Density::Compact, 12)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert!(
            long[0].contains('…') && long[0].chars().count() <= 12,
            "the title is cut to the width: {}",
            long[0]
        );
    }

    #[test]
    fn glyphs_tell_waiting_on_you_from_waiting_on_the_window_from_stale() {
        assert_eq!(look_glyph(Look::NeedsYou), "⏸");
        assert_eq!(look_glyph(Look::Paused), "⏳");
        assert_eq!(look_glyph(Look::Stale), "⌛");
    }

    #[test]
    fn a_comfortable_card_s_fourth_line_is_the_triad_when_the_task_has_one() {
        const TASK: &str = r#"{"id":"abcdef123456","title":"Login page","description":"","criteria":[],
            "repoPath":"/r/app","branch":null,"worktreePath":null,"state":"implementing","column":"Build",
            "waitingOnYou":false,"running":true,"queued":false,
            "retries":{"verify":0,"e2e":0,"ci":0,"total":1},"resumeTo":null,"reason":null,
            "workedMs":240000,"diff":{"added":142,"removed":18},"tests":{"passed":7,"total":9},
            "createdAt":"2026-10-22T23:24:22.089Z","updatedAt":"2026-10-22T23:24:22.089Z"}"#;
        let task: Task = serde_json::from_str(TASK).unwrap();
        let lines: Vec<String> = card_lines(&task, None, false, false, Density::Comfortable, 60)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert_eq!(lines.len(), 4);
        assert!(
            lines[3].contains("worked 4m · +142 −18 · tests 7/9"),
            "{lines:?}"
        );
        assert!(
            lines[2].contains("implementing · "),
            "the status line keeps the stage and age: {lines:?}"
        );
        let mut bare = task.clone();
        bare.worked_ms = None;
        bare.diff = None;
        bare.tests = None;
        let lines: Vec<String> = card_lines(&bare, None, false, false, Density::Comfortable, 60)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert_eq!(lines[3].trim(), "", "no numbers, no line: {lines:?}");
        assert_eq!(
            card_lines(&task, None, false, false, Density::Cozy, 60).len(),
            3,
            "cozy drops the triad"
        );
    }

    #[test]
    fn ordering_by_repo_names_each_group_and_keeps_the_selection_on_its_card() {
        let mut app = App::new(crate::testkit::dead_machine());
        for (i, repo) in ["/r/notch", "/r/luna-tui", "/r/notch"].iter().enumerate() {
            let task: Task = serde_json::from_str(&format!(
                r#"{{"id":"{i}{i}{i}{i}{i}{i}{i}{i}0000","title":"Ticket {i}","description":"","criteria":[],
                "repoPath":"{repo}","branch":null,"worktreePath":null,"state":"draft","column":"Intake",
                "waitingOnYou":false,"running":false,"queued":false,
                "retries":{{"verify":0,"e2e":0,"ci":0,"total":0}},"resumeTo":null,"reason":null,
                "createdAt":"2026-10-2{i}T10:00:00.000Z","updatedAt":"2026-10-22T23:24:22.089Z"}}"#
            ))
            .unwrap();
            app.tasks.push(task);
        }
        app.group = GroupBy::Repo;
        app.selection[0] = 2;
        let mut terminal = Terminal::new(TestBackend::new(60, 24)).unwrap();
        terminal
            .draw(|f| render_column(f, f.area(), &app, 0, true))
            .unwrap();
        let buffer = terminal.backend().buffer().clone();
        let rows: Vec<String> = (0..24)
            .map(|y| {
                (0..60)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect()
            })
            .collect();
        let text = rows.join("\n");
        assert!(text.contains("── luna-tui 1 ──"), "{text}");
        assert!(text.contains("── notch 2 ──"), "{text}");
        let luna = rows.iter().position(|r| r.contains("── luna-tui")).unwrap();
        let notch = rows.iter().position(|r| r.contains("── notch")).unwrap();
        assert!(luna < notch, "groups in name order: {text}");
        let selected = rows
            .iter()
            .find(|r| r.contains("› "))
            .expect("a highlighted row");
        assert!(
            selected.contains("Ticket"),
            "the highlight sits on a card, not a separator: {selected}"
        );
    }

    #[test]
    fn the_design_report_wraps_long_findings_so_their_whole_text_can_be_read() {
        let tail = "THE-END-OF-A-LONG-BODY";
        let report: crate::design::DesignReport = serde_json::from_value(serde_json::json!({
            "kind": "audit", "target": "staging", "level": "AA", "mode": "gate", "notes": [],
            "findings": [{ "severity": "blocker", "title": "a title", "body": format!("{} {tail}", "word ".repeat(40)) }]
        })).unwrap();
        let mut terminal = Terminal::new(TestBackend::new(50, 20)).unwrap();
        terminal
            .draw(|f| render_design_report(f, &report, 0))
            .unwrap();
        let buffer = terminal.backend().buffer().clone();
        let text: String = (0..20)
            .map(|y| {
                (0..50)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains(tail), "{text}");
    }

    #[test]
    fn the_inbox_says_caught_up_when_empty_and_lists_the_split_s_tickets_otherwise() {
        let mut app = App::new(crate::testkit::dead_machine());
        let render = |app: &App| {
            let mut terminal = Terminal::new(TestBackend::new(120, 12)).unwrap();
            terminal
                .draw(|f| render_inbox(f, f.area(), app, app.inbox.as_ref().unwrap()))
                .unwrap();
            let buffer = terminal.backend().buffer().clone();
            (0..12)
                .map(|y| {
                    (0..120)
                        .map(|x| buffer[(x, y)].symbol().to_string())
                        .collect::<String>()
                })
                .collect::<Vec<_>>()
                .join("\n")
        };
        app.inbox = Some(InboxState::default());
        assert!(render(&app).contains("caught up"));
        let task: Task = serde_json::from_str(
            r#"{"id":"abcdef123456","title":"Login page","description":"","criteria":[],
            "repoPath":"/r/luna-tui","branch":null,"worktreePath":null,"state":"awaiting_approval","column":"Triage",
            "waitingOnYou":true,"running":false,"queued":false,
            "retries":{"verify":0,"e2e":0,"ci":0,"total":0},"resumeTo":null,"reason":null,
            "createdAt":"2026-10-22T23:24:22.089Z","updatedAt":"2026-10-22T23:24:22.089Z"}"#,
        )
        .unwrap();
        app.tasks.push(task);
        let text = render(&app);
        assert!(text.contains("Approve 1"), "{text}");
        assert!(text.contains("luna-tui · Login page"), "{text}");
        assert!(text.contains("approve plan"), "{text}");
        assert!(!text.contains("caught up"), "{text}");
    }

    #[test]
    fn a_marked_card_wears_a_diamond_and_the_header_counts_the_marks() {
        let mut app = App::new(crate::testkit::dead_machine());
        let task: Task = serde_json::from_str(
            r#"{"id":"abcdef123456","title":"Login page","description":"","criteria":[],
            "repoPath":"/r/app","branch":null,"worktreePath":null,"state":"draft","column":"Intake",
            "waitingOnYou":false,"running":false,"queued":false,
            "retries":{"verify":0,"e2e":0,"ci":0,"total":0},"resumeTo":null,"reason":null,
            "createdAt":"2026-10-22T23:24:22.089Z","updatedAt":"2026-10-22T23:24:22.089Z"}"#,
        )
        .unwrap();
        app.tasks.push(task.clone());
        assert!(
            !card_lines(&task, None, false, false, Density::Cozy, 60)[0]
                .to_string()
                .contains('◆')
        );
        assert!(
            card_lines(&task, None, true, false, Density::Cozy, 60)[0]
                .to_string()
                .contains('◆')
        );
        app.marked.insert(task.id.clone());
        app.online = true;
        let text: String = header_line(&app)
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect();
        assert!(text.contains("1 marked"), "{text}");
    }

    #[test]
    fn the_header_shows_running_over_slots_and_a_draining_chip() {
        let mut app = App::new(crate::testkit::dead_machine());
        app.online = true;
        let text = |app: &App| {
            header_line(app)
                .spans
                .iter()
                .map(|s| s.content.to_string())
                .collect::<String>()
        };
        assert!(text(&app).contains("0 running"), "{}", text(&app));
        app.slots = Some(crate::model::Slots {
            max: 4,
            active: 3,
            draining: false,
        });
        assert!(text(&app).contains("0/4 running"), "{}", text(&app));
        assert!(!text(&app).contains("DRAINING"));
        app.slots = Some(crate::model::Slots {
            max: 4,
            active: 3,
            draining: true,
        });
        assert!(text(&app).contains("[DRAINING]"), "{}", text(&app));
    }

    #[test]
    fn a_card_that_changed_since_the_board_was_last_open_wears_a_dot() {
        let task: Task = serde_json::from_str(
            r#"{"id":"abcdef123456","title":"Login page","description":"","criteria":[],
            "repoPath":"/r/luna-tui","branch":null,"worktreePath":null,"state":"escalated","column":"Build",
            "waitingOnYou":false,"running":false,"queued":false,
            "retries":{"verify":0,"e2e":0,"ci":0,"total":0},"resumeTo":null,"reason":"deliver failed",
            "createdAt":"2026-10-22T20:00:00.000Z","updatedAt":"2026-10-22T23:24:22.089Z"}"#,
        )
        .unwrap();
        assert!(
            card_lines(&task, None, false, true, Density::Cozy, 60)[0]
                .to_string()
                .contains('•')
        );
        assert!(
            !card_lines(&task, None, false, false, Density::Cozy, 60)[0]
                .to_string()
                .contains('•')
        );
    }

    #[test]
    fn the_digest_groups_what_changed_newest_first() {
        let mut app = App::new(crate::testkit::dead_machine());
        app.last_seen_secs = crate::model::unix_secs("2026-10-22T21:00:00Z");
        let task: Task = serde_json::from_str(
            r#"{"id":"abcdef123456","title":"Login page","description":"","criteria":[],
            "repoPath":"/r/luna-tui","branch":null,"worktreePath":null,"state":"escalated","column":"Build",
            "waitingOnYou":false,"running":false,"queued":false,
            "retries":{"verify":0,"e2e":0,"ci":0,"total":0},"resumeTo":null,"reason":"deliver failed",
            "createdAt":"2026-10-22T20:00:00.000Z","updatedAt":"2026-10-22T23:24:22.089Z"}"#,
        )
        .unwrap();
        app.tasks.push(task);
        app.digest = Some(DigestState::default());
        let mut terminal = Terminal::new(TestBackend::new(120, 12)).unwrap();
        terminal
            .draw(|f| render_digest(f, f.area(), &app, app.digest.as_ref().unwrap()))
            .unwrap();
        let buffer = terminal.backend().buffer().clone();
        let text = (0..12)
            .map(|y| {
                (0..120)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains("Escalated"), "{text}");
        assert!(text.contains("luna-tui · Login page"), "{text}");
        assert!(text.contains("deliver failed"), "{text}");
        assert_eq!(age_secs(7200), "2h");
    }

    #[test]
    fn header_names_the_product_luna_tui() {
        let mut app = App::new(crate::testkit::dead_machine());
        let text: String = header_line(&app)
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect();
        assert!(text.contains("Luna TUI"), "{text}");
        assert!(!text.contains("Hardness"), "{text}");
        app.online = true;
        let text: String = header_line(&app)
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect();
        assert!(text.contains("Luna TUI"), "{text}");
    }

    #[test]
    fn floor_fits_80x24_and_shows_the_numbers() {
        let text = render(80, 22, &floor());
        assert!(text.contains("Floor · since 2026-10-16"));
        assert!(text.contains("1.5h / –"), "{text}");
        assert!(text.contains("83%"));
        assert!(text.contains("$12.50"));
        assert!(text.contains("2 · 1/4 · –"));
        assert!(text.contains("verifying"));
        assert!(!text.contains("a very long escalation reason that cannot fit"));
    }

    #[test]
    fn the_floor_lists_the_gates_answered_within_sla_and_the_wait_per_gate() {
        let text = render(80, 24, &floor());
        assert!(text.contains("Gates answered · within SLA"), "{text}");
        assert!(text.contains("8 · 75%"), "{text}");
        assert!(
            text.contains("wait approval median") && text.contains("30m"),
            "{text}"
        );
        assert!(
            text.contains("wait ship median"),
            "a gate with no median still has its row: {text}"
        );
    }

    #[test]
    fn an_overdue_ticket_s_card_leads_with_a_red_bang_names_its_issue_and_a_warning_stage_turns_the_age_yellow()
     {
        let task: Task = serde_json::from_str(&crate::model::tests::jira_task_json()).unwrap();
        let lines = card_lines(&task, None, false, false, Density::Cozy, 60);
        let text: Vec<String> = lines.iter().map(|l| l.to_string()).collect();
        assert!(text[0].contains("‼ Login page"), "{}", text[0]);
        let bang = lines[0]
            .spans
            .iter()
            .find(|s| s.content.contains('‼'))
            .unwrap();
        assert_eq!(bang.style.fg, Some(c(RED)));
        assert!(bang.style.add_modifier.contains(Modifier::BOLD));
        let title = lines[0]
            .spans
            .iter()
            .find(|s| s.content == "Login page")
            .unwrap();
        assert_eq!(title.style.fg, Some(c(RED)), "the head line is red");
        assert_eq!(text[1], "  #abcdef12 · PLAT-123");
        let age = lines[2]
            .spans
            .iter()
            .find(|s| s.content.starts_with(" · "))
            .unwrap();
        assert_eq!(
            age.style.fg,
            Some(c(RED)),
            "an overdue card's age is red too"
        );
        let compact = card_lines(&task, None, false, false, Density::Compact, 40);
        assert!(compact[0].to_string().starts_with("‼ "), "{}", compact[0]);

        let mut warn = task.clone();
        warn.sla.as_mut().unwrap().gate = None;
        let lines = card_lines(&warn, None, false, false, Density::Cozy, 60);
        assert!(
            !lines[0].to_string().contains('‼'),
            "no clock past: no bang"
        );
        let age = lines[2]
            .spans
            .iter()
            .find(|s| s.content.starts_with(" · "))
            .unwrap();
        assert_eq!(
            age.style.fg,
            Some(c(YELLOW)),
            "the stage past 80% turns the age yellow"
        );
        let mut unlinked = warn.clone();
        unlinked.jira = None;
        assert_eq!(
            card_lines(&unlinked, None, false, false, Density::Cozy, 60)[1].to_string(),
            "  #abcdef12"
        );
    }

    #[test]
    fn the_header_counts_the_overdue_tickets_with_a_red_bang() {
        let mut app = App::new(crate::testkit::dead_machine());
        app.online = true;
        let task: Task = serde_json::from_str(&crate::model::tests::jira_task_json()).unwrap();
        app.tasks.push(task);
        let line = header_line(&app);
        let text: String = line.spans.iter().map(|s| s.content.to_string()).collect();
        assert!(text.contains("‼ 1 overdue"), "{text}");
        assert_eq!(
            line.spans
                .iter()
                .find(|s| s.content.contains('‼'))
                .unwrap()
                .style
                .fg,
            Some(c(RED))
        );
        app.tasks[0].sla = None;
        let text: String = header_line(&app)
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect();
        assert!(!text.contains('‼'), "no count at zero: {text}");
    }

    #[test]
    fn floor_with_no_numbers_and_tiny_terminals_do_not_panic() {
        render(80, 22, &FloorState::default());
        render(20, 5, &floor());
        render(140, 30, &floor());
    }

    #[test]
    fn stage_rows_merge_runs_and_cost_sorted_by_name() {
        let rows = stage_rows(floor().d7.as_ref().unwrap());
        let names: Vec<&str> = rows.iter().map(|r| r[0].as_str()).collect();
        assert_eq!(names, ["implementing", "shipping", "verifying"]);
        assert_eq!(rows[1][1], "–");
        assert_eq!(rows[1][4], "$0.40");
        assert_eq!(rows[2][2], "1.5m");
    }

    #[test]
    fn evidence_lines_show_verdict_count_and_three_paths() {
        let v: Value = serde_json::json!({"verdict":"pass","artifactCount":5,
            "thumbnails":["/a.png","/b.png","/c.png","/d.png"]});
        assert_eq!(
            evidence_lines(&v),
            ["verdict: pass", "5 artifacts", "/a.png", "/b.png", "/c.png"]
        );
        let one: Value = serde_json::json!({"verdict":"skipped","artifactCount":1});
        assert_eq!(evidence_lines(&one), ["verdict: skipped", "1 artifact"]);
        assert!(evidence_lines(&Value::Null).is_empty());
    }

    #[test]
    fn the_note_prompt_at_the_ship_gate_shows_the_note_convention() {
        assert_eq!(
            reason_placeholder("awaiting_ship"),
            Some("what to change (t=12.5 scene=<id> el=<id> …)")
        );
        assert_eq!(reason_placeholder("awaiting_approval"), None);
    }

    #[test]
    fn evidence_lines_render_a_video_pack_in_order() {
        let v: Value = serde_json::json!({"verdict":"pass","artifactCount":6,"thumbnails":["/a.png"],
            "format":"video","summary":"Show the cart total. 2 scenarios: 2 passed. Shown as video; risk medium. And a fourth sentence that must not appear because only three lines are kept after wrapping at the width of the pane for sure.",
            "scenarios":[{"text":"Total shows","result":"pass"},{"text":"Zero on empty","result":"fail"},{"text":"Updates","result":"partial"},{"text":"Odd"}],
            "media":[{"label":"walkthrough.mp4","url":"https://x/w.mp4"},{"label":"cover.jpg","url":"https://x/c.jpg"}],
            "video":{"verdict":"ship","scores":{"hook":9,"clarity":8,"truth":7},
                "defects":[{"priority":"P0","t":12.5,"scene":"cart","symptom":"headline cut off"},{"priority":"P1","t":3.0,"scene":null,"symptom":"voice late"},{"priority":"P2","t":9.0,"scene":"x","symptom":"third"}]}});
        let lines = evidence_lines(&v);
        assert_eq!(lines[0], "format: video");
        let summary: Vec<&String> = lines
            .iter()
            .skip(1)
            .take_while(|l| !l.starts_with("verdict:"))
            .collect();
        assert_eq!(summary.len(), 3, "{lines:?}");
        assert!(summary[0].starts_with("Show the cart total."));
        assert!(
            summary.iter().all(|l| l.chars().count() <= 80),
            "{summary:?}"
        );
        let rest: Vec<&str> = lines
            .iter()
            .skip(1 + summary.len())
            .map(String::as_str)
            .collect();
        assert_eq!(
            rest,
            [
                "verdict: pass",
                "6 artifacts",
                "/a.png",
                "✓ Total shows",
                "✗ Zero on empty",
                "~ Updates",
                "? Odd",
                "media: walkthrough.mp4  https://x/w.mp4",
                "media: cover.jpg  https://x/c.jpg",
                "critic: ship · 8.0/10 · 3 defects",
                "P0 @12.5 cart: headline cut off",
                "P1 @3.0: voice late",
            ]
        );
    }

    #[test]
    fn evidence_lines_render_a_captures_pack_and_say_why_it_degraded() {
        let media: Vec<Value> = (1..=8)
            .map(|i| serde_json::json!({"label":format!("m{i}"),"url":format!("/u{i}")}))
            .collect();
        let v: Value = serde_json::json!({"verdict":"pass","artifactCount":2,"format":"captures","note":"the video image is not built",
            "summary":"Short.","media":media});
        let lines = evidence_lines(&v);
        assert_eq!(
            lines[0],
            "format: captures (degraded: the video image is not built)"
        );
        assert_eq!(lines[1], "Short.");
        assert_eq!(lines.iter().filter(|l| l.starts_with("media: ")).count(), 6);
        assert!(!lines.iter().any(|l| l.starts_with("critic:")));
    }

    #[test]
    fn evidence_lines_keep_the_legacy_shape_without_a_pack() {
        let v: Value = serde_json::json!({"verdict":"pass","artifactCount":1,"scenarios":[]});
        assert_eq!(evidence_lines(&v), ["verdict: pass", "1 artifact"]);
    }

    #[test]
    fn rules_lines_show_counts_bias_and_truncate_to_twelve() {
        let md: String = (1..=15)
            .map(|i| format!("- rule {i} {}\n", "x".repeat(40)))
            .collect();
        let v: Value = serde_json::json!({"markdown": md, "incidents": 2, "patterns": 1,
            "calibration": {"estLocBias": 1.4}});
        let lines = rules_lines(&v, 20);
        assert_eq!(lines[0], "2 incident(s) · 1 pattern(s) · estLocBias 1.4");
        assert_eq!(lines.len(), 1 + 12 + 1);
        assert_eq!(lines[1].chars().count(), 20);
        assert_eq!(lines[13], "… +3 more");
        assert!(rules_lines(&Value::Null, 20).is_empty());
        assert!(rules_lines(&serde_json::json!({"markdown": "  \n"}), 20).is_empty());
    }

    #[test]
    fn rules_lines_list_the_fact_promotions_as_plain_text_even_with_nothing_else() {
        let v: Value = serde_json::json!({"factPromotions": [{"id": "f1", "text": "CI=1\u{1b}[2J\nx", "section": "Commands"}, {"id": "f2", "text": "pnpm test", "section": "Tests"}]});
        let lines = rules_lines(&v, 60);
        assert_eq!(
            lines,
            vec![
                "0 incident(s) · 0 pattern(s)".to_string(),
                "promote to Commands: CI=1 [2J x".to_string(),
                "promote to Tests: pnpm test".to_string()
            ]
        );
    }

    #[test]
    fn the_rules_text_of_a_retro_is_plain_whatever_the_model_wrote() {
        let hostile = "A\u{1b}[31mB\rC\u{7}D\u{202e}E";
        let v: Value = serde_json::json!({"markdown": format!("- {hostile}\n- ok"), "factPromotions": [{"text": hostile, "section": hostile}]});
        let lines = rules_lines(&v, 80);
        let all = lines.join("\n");
        for bad in ['\u{1b}', '\r', '\u{7}', '\u{202e}'] {
            assert!(!all.contains(bad), "{bad:?} reached a rules line: {all:?}");
        }
        assert!(
            lines.contains(&"- A [31mB C D E".to_string()) && lines.contains(&"- ok".to_string()),
            "{lines:?}"
        );
    }

    #[test]
    fn rules_lines_add_the_recalibration_and_prompt_update_counts_when_present() {
        let v: Value = serde_json::json!({"markdown": "- one\n", "incidents": 1, "patterns": 0,
            "recalibration": [{"dimension": "size"}, {"dimension": "risk"}], "promptUpdates": [{"pack": "implementing", "change": "x"}]});
        let lines = rules_lines(&v, 40);
        assert_eq!(lines[0], "1 incident(s) · 0 pattern(s)");
        assert_eq!(lines[1], "recalibration: 2 · prompt updates: 1");
        assert_eq!(lines[2], "- one");
        // A retro that proposed no rules text but did recalibrate still shows what it learned.
        let only: Value =
            serde_json::json!({"markdown": "", "recalibration": [{"dimension": "size"}]});
        assert_eq!(
            rules_lines(&only, 40),
            vec![
                "0 incident(s) · 0 pattern(s)".to_string(),
                "recalibration: 1 · prompt updates: 0".to_string()
            ]
        );
    }
}

#[cfg(test)]
mod pr_tests {
    use ratatui::{Terminal, backend::TestBackend};

    use super::*;
    use crate::model::{PrSnapshot, PullRequest};

    fn pr(
        number: u64,
        title: &str,
        split: &str,
        checks: &str,
        local: bool,
        task: bool,
    ) -> PullRequest {
        let local = if local { "\"/r/app\"" } else { "null" };
        let task = if task {
            r#"{"id":"t1","state":"ci_watch","route":"ci_fix"}"#
        } else {
            "null"
        };
        let failed = if checks == "failure" {
            r#"[{"name":"lint","state":"FAILURE","url":null}]"#
        } else {
            "[]"
        };
        serde_json::from_str(&format!(
            r#"{{"repo":"acme/app","number":{number},"title":"{title}","url":"u","author":"them","mine":false,"reviewRequested":true,
            "isDraft":false,"headRef":"h","baseRef":"main","fromFork":false,"reviewDecision":"APPROVED","mergeable":"MERGEABLE",
            "checks":{{"state":"{checks}","passed":2,"total":3,"failed":{failed}}},"unresolvedThreads":2,"split":"{split}",
            "localPath":{local},"task":{task},"updatedAt":"2026-10-27T09:00:00Z"}}"#
        ))
        .unwrap()
    }

    fn app_with(prs: Vec<PullRequest>) -> App {
        let mut app = App::new(crate::testkit::dead_machine());
        app.tasks.clear();
        app.prs = PrSnapshot {
            prs,
            polled_at: Some("2026-10-27T10:00:00Z".to_string()),
            error: None,
            ..Default::default()
        };
        app.pulls = Some(PullsState::default());
        app.online = true;
        app.toast = None;
        app
    }

    fn render(width: u16, height: u16, app: &App) -> String {
        let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
        terminal.draw(|f| draw(f, app)).unwrap();
        let buffer = terminal.backend().buffer().clone();
        (0..height)
            .map(|y| {
                (0..width)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    fn clone_of(state: &str, error: Option<&str>) -> crate::model::CloneStatus {
        crate::model::CloneStatus {
            repo: "acme/app".into(),
            dest: "/code/app".into(),
            state: state.into(),
            started_at: "2026-10-27T10:00:00Z".into(),
            finished_at: None,
            error: error.map(str::to_string),
        }
    }

    #[test]
    fn a_cloning_repo_has_a_line_with_its_age_and_a_failed_one_its_last_error_line() {
        let now = unix_secs("2026-10-27T10:02:30Z").unwrap();
        let line = |c: &crate::model::CloneStatus| clone_line(c, now).map(|l| l.to_string());
        let text = line(&clone_of("cloning", None)).unwrap();
        assert!(
            text.ends_with("cloning acme/app into /code/app · 2m"),
            "{text}"
        );
        let failed = line(&clone_of(
            "failed",
            Some("Cloning into 'app'...\nfatal: repository not found"),
        ))
        .unwrap();
        assert!(
            failed.ends_with("clone of acme/app failed: fatal: repository not found"),
            "{failed}"
        );
        assert_eq!(
            line(&clone_of("done", None)),
            None,
            "a landed clone is a toast, not a line"
        );
    }

    #[test]
    fn the_pr_view_lists_the_clones_and_a_row_of_a_cloning_repo_says_cloning_not_read_only() {
        let mut app = app_with(vec![
            pr(
                12,
                "Export CSV",
                "review_requested",
                "success",
                false,
                false,
            ),
            pr(
                13,
                "Other repo",
                "review_requested",
                "success",
                false,
                false,
            ),
        ]);
        app.prs.prs[1].repo = "acme/other".into();
        let plain = render(120, 20, &app);
        let row = |text: &str, n: &str| {
            text.lines()
                .find(|l| l.contains(n))
                .unwrap_or_default()
                .to_string()
        };
        assert!(
            row(&plain, "#12 Export").contains('⌂')
                && !row(&plain, "#12 Export").contains("cloning"),
            "{plain}"
        );
        app.prs.clones = vec![clone_of("cloning", None)];
        let text = render(120, 20, &app);
        assert!(
            row(&text, "#12 Export").contains("cloning") && !row(&text, "#12 Export").contains('⌂'),
            "{text}"
        );
        assert!(
            text.contains("acme/app into /code/app"),
            "the clone has its own line: {text}"
        );
        assert!(
            !row(&text, "#13 Other").contains("cloning"),
            "another repo is untouched: {text}"
        );
        app.prs.clones = vec![clone_of("failed", Some("fatal: repository not found"))];
        let text = render(120, 20, &app);
        assert!(
            text.contains("clone of acme/app failed: fatal: repository not found"),
            "{text}"
        );
        assert!(
            row(&text, "#12 Export").contains('⌂'),
            "a failed clone leaves the row read-only: {text}"
        );
    }

    #[test]
    fn the_header_counts_every_split_and_a_row_shows_checks_review_threads_and_its_tag() {
        let app = app_with(vec![
            pr(12, "Export CSV", "review_requested", "failure", true, false),
            pr(
                13,
                "A very long pull request title that will not fit in a narrow terminal at all",
                "review_requested",
                "pending",
                false,
                false,
            ),
            pr(14, "Ready one", "ready_to_merge", "success", true, true),
        ]);
        let text = render(120, 20, &app);
        assert!(text.contains("Review requested 2"), "{text}");
        assert!(text.contains("Ready to merge 1"), "{text}");
        assert!(text.contains("polled"), "{text}");
        let row = text
            .lines()
            .find(|l| l.contains("#12") && l.contains("Export CSV"))
            .unwrap_or_default()
            .to_string();
        assert!(
            row.starts_with("│▌ ✗ ▌app "),
            "selected, red checks, the repo bar then the repo's name without its owner: {row}"
        );
        assert!(
            !row.contains("@them") && !row.contains("lint"),
            "author and check names leave the row: {row}"
        );
        let second = text
            .lines()
            .find(|l| l.contains("#13"))
            .unwrap_or_default()
            .to_string();
        let col = |line: &str, needle: &str| line.find(needle).map(|i| line[..i].chars().count());
        assert_eq!(col(&row, "#12"), col(&second, "#13"), "numbers line up");
        assert_eq!(
            col(&row, "Export"),
            col(&second, "A very"),
            "titles line up"
        );
        assert!(
            second.contains("…") && second.contains("⌂"),
            "a long title is cut, no checkout is a tag: {second}"
        );
        let mut ready = app_with(vec![pr(
            14,
            "Ready one",
            "ready_to_merge",
            "success",
            true,
            true,
        )]);
        ready.pulls = Some(PullsState {
            split: PrSplit::ReadyToMerge,
            cursor: 0,
            ..Default::default()
        });
        let third = render(120, 20, &ready)
            .lines()
            .find(|l| l.contains("#14") && l.contains("Ready one"))
            .unwrap_or_default()
            .to_string();
        assert!(
            third.contains("ci fix")
                && third.contains("✓")
                && ["◐", "◓", "◑", "◒"].iter().any(|f| third.contains(f)),
            "a running task is a spinner and what it does: {third}"
        );
        // The detail pane shows the selected PR with the fields the row dropped.
        assert!(text.contains("acme/app#12  Export CSV"), "{text}");
        assert!(text.contains("@them · h → main"), "{text}");
        assert!(
            text.contains("✗ lint") && text.contains("✗ 1 of 3 failed"),
            "{text}"
        );
        assert!(text.contains("approved · 2 unresolved threads"), "{text}");
        assert!(
            text.contains("m ") && text.contains("off: a check is red"),
            "{text}"
        );
        assert!(text.contains("[pulls]"), "{text}");

        let text = render(80, 20, &app);
        assert!(
            !text.contains("@them"),
            "no detail pane under 100 columns: {text}"
        );
        let row = text
            .lines()
            .find(|l| l.contains("#12"))
            .unwrap_or_default()
            .to_string();
        assert!(row.contains("Export CSV") && row.contains("✗"), "{row}");
        assert!(!text.contains("\u{2588}"), "nothing overflows: {text}");
    }

    #[test]
    fn the_list_scrolls_to_keep_the_selected_pr_in_view() {
        let prs: Vec<PullRequest> = (1..=40)
            .map(|n| {
                pr(
                    n,
                    &format!("Pull {n}"),
                    "review_requested",
                    "success",
                    true,
                    false,
                )
            })
            .collect();
        let mut app = app_with(prs);
        app.pulls = Some(PullsState {
            split: PrSplit::ReviewRequested,
            cursor: 30,
            ..Default::default()
        });
        let text = render(80, 14, &app);
        assert!(
            text.contains("#31") && text.contains("Pull 31"),
            "the selected row shows: {text}"
        );
        assert!(
            !text.contains("#1 ") && !text.contains("#40"),
            "a window around the cursor, not the top: {text}"
        );
        let mut owner_less = app_with(vec![pr(
            7,
            "Bare",
            "review_requested",
            "success",
            true,
            false,
        )]);
        owner_less.prs.prs[0].repo = "app".into();
        assert!(
            render(80, 14, &owner_less).contains("▌app "),
            "a repo without an owner prints whole"
        );
    }

    #[test]
    fn the_header_says_it_is_polling_while_a_poll_runs() {
        let mut app = app_with(vec![pr(
            14,
            "Ready one",
            "ready_to_merge",
            "success",
            true,
            false,
        )]);
        assert!(!render(100, 14, &app).contains("polling GitHub"));
        app.prs_polling = true;
        let text = render(100, 14, &app);
        assert!(
            text.contains("polling GitHub…") && !text.contains("polled "),
            "{text}"
        );
    }

    #[test]
    fn the_merge_confirm_the_clone_prompt_and_the_actions_menu_draw_over_the_view() {
        let mut app = app_with(vec![pr(
            14,
            "Ready one",
            "ready_to_merge",
            "success",
            true,
            false,
        )]);
        app.pulls = Some(PullsState {
            split: PrSplit::ReadyToMerge,
            cursor: 0,
            ..Default::default()
        });
        app.mode = Mode::ConfirmMerge {
            repo: "acme/app".into(),
            number: 14,
        };
        let merge = render(100, 14, &app);
        assert!(
            merge.contains(" Merge? ")
                && merge.contains("acme/app#14  Ready one")
                && merge.contains("Merged the way the repo allows"),
            "{merge}"
        );
        assert!(
            merge.contains(" y ")
                && merge.contains(" yes ")
                && merge.contains(" n ")
                && merge.contains(" no"),
            "the same yes / no chips as a delete: {merge}"
        );
        app.mode = Mode::ConfirmClose {
            repo: "acme/app".into(),
            number: 14,
        };
        let text = render(100, 14, &app);
        assert!(
            text.contains(" Close PR? ")
                && text.contains("acme/app#14  Ready one")
                && text.contains("Closed without merging. Its branch stays."),
            "{text}"
        );
        app.mode = Mode::ClonePrompt {
            repo: "acme/app".into(),
            number: 1,
            query: "proj".into(),
            all: vec!["/r".into(), "/r/projects".into()],
            cursor: 0,
            then: Some(crate::model::PrAction::Review),
        };
        let text = render(100, 20, &app);
        assert!(
            text.contains("clone acme/app into")
                && text.contains("/r/projects/app")
                && !text.contains("▌ /r/app"),
            "{text}"
        );
        app.mode = Mode::PrActions { cursor: 0 };
        let text = render(100, 30, &app);
        assert!(
            text.contains("merge, delete the branch")
                && !text.contains("review is for other people's PRs"),
            "{text}"
        );
        assert!(
            text.contains("↳ threads are answered on your own PRs"),
            "{text}"
        );
        assert!(
            text.contains("@them · h → main"),
            "the menu carries the PR widget: {text}"
        );
    }

    /// The study measured this footer at 113 cells: at 100 columns it drops its lowest hints whole and ends with the help hint.
    #[test]
    fn the_footer_fits_a_hundred_columns_and_ends_with_the_help_hint() {
        let mut app = app_with(vec![pr(
            14,
            "Ready one",
            "ready_to_merge",
            "success",
            true,
            false,
        )]);
        app.pulls = Some(PullsState {
            split: crate::pulls::PrSplit::ReadyToMerge,
            cursor: 0,
            ..Default::default()
        });
        for width in [40u16, 60, 80, 100, 140] {
            let line = footer_line(&app, width);
            let text: String = line.spans.iter().map(|s| s.content.to_string()).collect();
            assert!(
                line.width() <= width as usize,
                "{width}: {} cells: {text}",
                line.width()
            );
            assert!(text.trim_end().ends_with("?  all keys"), "{width}: {text}");
        }
        let text: String = footer_line(&app, 100)
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect();
        assert!(
            text.contains(" m  merge ") && text.contains(" o  open ") && text.contains(" R  poll "),
            "{text}"
        );
        assert!(
            !text.contains("threads"),
            "the lowest hints went first: {text}"
        );
    }
}

#[cfg(test)]
mod slack_render_tests {
    use ratatui::{Terminal, backend::TestBackend};

    use super::*;
    use crate::model::{SlackMetrics, SlackSnapshot, unix_secs};
    use crate::slack::{WatchesState, fixtures::snapshot};

    fn app_with(snapshot: SlackSnapshot) -> App {
        let mut app = App::new(crate::testkit::dead_machine());
        app.tasks.clear();
        app.slack_snapshot = snapshot;
        app.slack = Some(SlackState::default());
        app.online = true;
        app.toast = None;
        app
    }

    fn render(width: u16, height: u16, app: &App) -> String {
        let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
        terminal.draw(|f| draw(f, app)).unwrap();
        let buffer = terminal.backend().buffer().clone();
        (0..height)
            .map(|y| {
                (0..width)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    #[test]
    fn the_wide_view_is_a_strip_a_list_and_a_pane_and_the_narrow_one_shortens_the_strip() {
        let mut snapshot = snapshot();
        snapshot.items[0].count = 3;
        let app = app_with(snapshot);
        let text = render(120, 40, &app);
        assert!(
            text.contains("Needs reply 1")
                && text.contains("Waiting on them 0")
                && text.contains("FYI 1")
                && text.contains("Done 0"),
            "{text}"
        );
        assert!(
            text.contains("polled")
                && text.contains("⚡")
                && text.contains("live")
                && text.contains("[slack]"),
            "{text}"
        );
        let row = text
            .lines()
            .find(|l| l.contains("approve rollback") && l.contains("@marta"))
            .unwrap_or_default()
            .to_string();
        assert!(
            row.starts_with("│▌ P0 ▌#payments-oncall"),
            "selected, the priority, the channel bar then the name: {row}"
        );
        assert!(
            row.contains("approve rollback ×3") && row.contains("⎇"),
            "a collapsed thread says how many, a thread wears its tag: {row}"
        );
        assert!(
            !row.contains("checkout is returning"),
            "the message text stays in the pane: {row}"
        );
        assert!(
            text.contains("#payments-oncall · @marta")
                && text.contains("· thread")
                && text.contains("(3 replies) · 3 messages"),
            "{text}"
        );
        assert!(
            text.contains("@joão  I can run the rollback"),
            "the context, muted: {text}"
        );
        assert!(text.contains("P0 · blocker · reply expected"), "{text}");
        assert!(text.contains("why      production incident"), "{text}");
        assert!(
            text.contains("acme/app#212 (ci failed) · INC-4411"),
            "the linked PR's split and the refs: {text}"
        );
        assert!(text.contains("draft    Approve the rollback"), "{text}");
        assert!(
            text.contains("r  reply     ready")
                && text.contains("N  nudge     off: only while waiting on them"),
            "{text}"
        );
        assert!(text.contains("off: already P0"), "{text}");

        let text = render(80, 30, &app);
        assert!(
            text.contains("Reply 1") && text.contains("Wait 0") && text.contains("Snz 0"),
            "short labels under 100 columns: {text}"
        );
        assert!(
            !text.contains("Waiting on them"),
            "the strip drops the long labels; the list keeps its title: {text}"
        );
        assert!(
            !text.contains("· @marta ·"),
            "no pane under 100 columns: {text}"
        );
        let row = text
            .lines()
            .find(|l| l.contains("approve rollback"))
            .unwrap_or_default()
            .to_string();
        assert!(
            row.contains("P0") && row.contains("#payments-oncall") && row.contains("@marta"),
            "{row}"
        );
        assert!(!text.contains("\u{2588}"), "nothing overflows: {text}");
    }

    #[test]
    fn a_reopened_item_a_socket_outage_and_an_error_all_show() {
        let mut broken = snapshot();
        broken.items[0].reopened_at = Some("2026-10-28T10:00:00Z".into());
        broken.items[0].linked.task_id = Some("abcdef123456".into());
        broken.socket = "disconnected".into();
        broken.error = Some("rate limited".into());
        let app = app_with(broken);
        let text = render(120, 40, &app);
        assert!(
            text.contains("⚡") && text.contains("socket down") && text.contains("⚠ rate limited"),
            "{text}"
        );
        assert!(text.contains("new since you cleared it"), "{text}");
        let row = text
            .lines()
            .find(|l| l.contains("approve rollback"))
            .unwrap_or_default()
            .to_string();
        assert!(row.contains("↺⚙"), "reopened and already a ticket: {row}");
        assert!(
            text.contains("off: already a ticket") && text.contains("ticket   #abcdef12"),
            "{text}"
        );
        let mut off = app_with(snapshot());
        off.slack_snapshot.socket = "off".into();
        assert!(
            !render(120, 40, &off).contains("⚡"),
            "no socket indicator without an app token"
        );
    }

    #[test]
    fn an_overdue_item_is_red_with_its_tag_leads_its_split_and_is_counted_on_the_strip() {
        let now = unix_secs("2026-10-28T10:00:00Z").unwrap();
        let app = app_with(snapshot());
        let text = render(120, 40, &app);
        assert!(
            text.contains("‼ 1 overdue"),
            "the strip counts the overdue Decide item: {text}"
        );
        let row = text
            .lines()
            .find(|l| l.contains("approve rollback"))
            .unwrap_or_default()
            .to_string();
        assert!(
            !row.contains('‼'),
            "the P0 in Needs reply is due, not overdue: {row}"
        );
        assert!(
            text.contains("due      in") || text.contains("due      overdue"),
            "the pane says when the reply is due: {text}"
        );

        let mut app = app;
        app.slack.as_mut().unwrap().split = SlackSplit::Decide;
        app.slack.as_mut().unwrap().cursor = 0;
        let text = render(120, 40, &app);
        let row = text
            .lines()
            .find(|l| l.contains("approve rollback") && l.contains("@marta"))
            .unwrap_or_default()
            .to_string();
        assert!(
            row.contains("‼⎇"),
            "the overdue tag leads the thread's: {row}"
        );
        assert!(
            row.contains("P2 ▌#payments-oncall"),
            "the priority cell keeps its own text: {row}"
        );
        assert!(
            text.contains("due      overdue") && text.contains("(P2 · 1h SLA)"),
            "{text}"
        );

        let items = &app.slack_snapshot.items;
        let late = slack_row(&items[2], false, 110, now);
        let red: Vec<&Span> = late
            .spans
            .iter()
            .filter(|s| s.style.fg == Some(c(RED)))
            .collect();
        assert!(
            red.iter().any(|s| s.content.contains("approve rollback")),
            "the summary is red: {late:?}"
        );
        assert!(
            red.iter().any(|s| s.content.contains("2h")),
            "the age is red: {late:?}"
        );
        assert!(
            red.iter().any(|s| s.content.contains('‼')),
            "the tag is red: {late:?}"
        );
        assert!(
            late.spans
                .iter()
                .any(|s| s.content.starts_with("P2") && s.style.fg != Some(c(RED))),
            "the prio cell keeps its colour: {late:?}"
        );
        let soon = slack_row(&items[0], false, 110, now - 180);
        assert!(
            soon.spans
                .iter()
                .any(|s| s.content.contains("9m") && s.style.fg == Some(c(YELLOW))),
            "due in a minute, the age is yellow: {soon:?}"
        );
        let calm = slack_row(&items[0], false, 110, now - 600);
        assert!(
            calm.spans
                .iter()
                .any(|s| s.content.contains("2m") && s.style.fg == Some(c(SUBTEXT0))),
            "eight minutes out it is plain: {calm:?}"
        );
        assert_eq!(slack_tag(&items[0]).chars().count(), 2);
        assert_eq!(slack_tag(&items[2]).chars().count(), 3);

        let lines = slack_detail_lines(&items[0], 600, now - 300);
        let due = lines
            .iter()
            .find(|l| l.to_string().starts_with("due"))
            .map(|l| l.to_string())
            .unwrap_or_default();
        assert_eq!(due, "due      due in 3m (P0 · 10m SLA)");
        let lines = slack_detail_lines(&items[2], 3600, now);
        let due = lines
            .iter()
            .find(|l| l.to_string().starts_with("due"))
            .map(|l| l.to_string())
            .unwrap_or_default();
        assert_eq!(due, "due      overdue 1h (P2 · 1h SLA)");
        let lines = slack_detail_lines(&items[2], 0, now);
        assert!(
            lines
                .iter()
                .any(|l| l.to_string() == "due      overdue 1h (P2)"),
            "no SLA figure when the machine has none"
        );
        let lines = slack_detail_lines(&items[1], 3600, now);
        assert!(
            !lines.iter().any(|l| l.to_string().starts_with("due")),
            "nothing due, no line"
        );

        let mut none = app_with(snapshot());
        none.slack_snapshot.items[2].overdue = false;
        let strip = render(120, 40, &none)
            .lines()
            .next()
            .unwrap_or_default()
            .to_string();
        assert!(!strip.contains('‼'), "no count at zero: {strip}");
    }

    #[test]
    fn the_popups_draw_over_the_view() {
        let mut app = app_with(snapshot());
        app.slack.as_mut().unwrap().watches = Some(WatchesState { cursor: 1 });
        let text = render(120, 40, &app);
        assert!(text.contains(" Watches "), "{text}");
        assert!(
            text.contains("@platform-team")
                && text.contains("usergroup")
                && text.contains("S04ABCD")
                && text.contains("as mention"),
            "{text}"
        );
        let here = text
            .lines()
            .find(|l| l.contains("@here"))
            .unwrap_or_default()
            .to_string();
        assert!(
            here.contains("› on") && here.contains("broadcast") && here.contains("P2 · built-in"),
            "{here}"
        );
        assert!(
            text.contains("n add  e floor  d delete  space on/off  esc"),
            "{text}"
        );
        app.slack.as_mut().unwrap().watches = None;

        app.mode = Mode::SlackReply {
            id: "C0123:1730112345.0001".into(),
            area: TextArea::new(vec!["Approve the rollback, I'm on it.".into()]),
            vim: crate::vim::Vim::new(),
            nudge: false,
            draft: None,
        };
        let text = render(120, 40, &app);
        assert!(
            text.contains(" reply · #payments-oncall · thread with @marta "),
            "{text}"
        );
        assert!(
            text.contains("ctrl+s send  esc back") && text.contains(" NORMAL "),
            "{text}"
        );
        assert!(
            text.contains("─ context ─")
                && text.contains("@marta   checkout is returning 500s")
                && text.contains("@joão"),
            "{text}"
        );
        assert!(text.contains("Approve the rollback, I'm on it."), "{text}");

        app.mode = Mode::SlackSnooze {
            id: "C0123:1730112345.0001".into(),
            cursor: 2,
        };
        let text = render(120, 40, &app);
        assert!(
            text.contains(" snooze until ")
                && text.contains("▌ 3  tomorrow 9:00")
                && text.contains("next Monday 9:00"),
            "{text}"
        );

        app.mode = Mode::SlackTask {
            id: "C0123:1730112345.0001".into(),
            title: "approve rollback".into(),
            repo: None,
        };
        let text = render(120, 40, &app);
        assert!(
            text.contains(" ticket from #payments-oncall? ")
                && text.contains("title  approve rollback")
                && text.contains("none guessed"),
            "{text}"
        );

        app.mode = Mode::SlackWatchAdd {
            query: "@pl".into(),
            cursor: 0,
        };
        let text = render(120, 40, &app);
        assert!(
            text.contains(" add a watch ")
                && text.contains("@pl▏")
                && text.contains("a user group")
                && text.contains("loading…"),
            "{text}"
        );
        app.mode = Mode::SlackWatchAdd {
            query: "luna-tui".into(),
            cursor: 0,
        };
        assert!(render(120, 40, &app).contains("a keyword"));

        app.mode = Mode::SlackActions { cursor: 0 };
        let text = render(80, 40, &app);
        assert!(
            text.contains("reply: edit the draft, ctrl+s posts")
                && text.contains("↳ only while waiting on them"),
            "{text}"
        );
        assert!(
            text.contains("checkout is returning 500s since the 14:02"),
            "the menu carries the item under 100 columns: {text}"
        );
    }

    #[test]
    fn the_floor_gains_a_slack_block_when_the_metrics_came() {
        let metrics: SlackMetrics = serde_json::from_str(
            r#"{"since":"2026-10-21T00:00:00.000Z","items":{"P0":1,"P1":4,"P2":10,"P3":20},"replied":{"P0":1,"P1":3,"P2":2,"P3":0},
            "withinHour":3,"withinSla":{"P0":1,"P1":2,"P2":0,"P3":0},"sla":{"P0":600,"P1":1800,"P2":3600,"P3":3600},
            "timeToReply":{"P0":{"median":600,"p90":600},"P1":{"median":3600,"p90":7200},"P2":{"median":null,"p90":null},"P3":{"median":null,"p90":null}},"byDay":[]}"#,
        )
        .unwrap();
        let mut floor = super::tests::floor();
        floor.slack = Some((metrics.clone(), metrics));
        let mut terminal = Terminal::new(TestBackend::new(140, 40)).unwrap();
        terminal
            .draw(|f| render_floor(f, f.area(), &floor))
            .unwrap();
        let buffer = terminal.backend().buffer().clone();
        let text: String = (0..40)
            .map(|y| {
                (0..140)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect::<String>()
                    + "\n"
            })
            .collect();
        assert!(
            text.contains("Slack · 7d / 30d")
                && text.contains("within SLA")
                && text.contains("median / p90"),
            "{text}"
        );
        let p1 = text
            .lines()
            .find(|l| l.trim_start().starts_with("P1"))
            .unwrap_or_default()
            .to_string();
        assert!(
            p1.contains("4 / 4")
                && p1.contains("3 / 3")
                && p1.contains("2 · 67%")
                && p1.contains("1h / 2h"),
            "{p1}"
        );
        let p3 = text
            .lines()
            .find(|l| l.trim_start().starts_with("P3"))
            .unwrap_or_default()
            .to_string();
        assert!(p3.contains("0 · –"), "nothing replied, no share: {p3}");
        assert!(text.contains("within 1h") && text.contains("50%"), "{text}");
        assert!(
            text.contains("SLA targets") && text.contains("10m/30m/1h/1h (P0/P1/P2/P3)"),
            "{text}"
        );
        floor.slack = None;
        terminal
            .draw(|f| render_floor(f, f.area(), &floor))
            .unwrap();
        let buffer = terminal.backend().buffer().clone();
        let text: String = (0..40)
            .map(|y| {
                (0..140)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect::<String>()
            })
            .collect();
        assert!(!text.contains("Slack ·"), "nothing without the metrics");
    }

    /// The study measured this footer at 135 cells: at 100 columns it drops its lowest hints whole and ends with the help hint.
    #[test]
    fn the_footer_fits_a_hundred_columns_and_ends_with_the_help_hint() {
        let app = app_with(snapshot());
        for width in [40u16, 60, 80, 100, 140] {
            let line = footer_line(&app, width);
            let text: String = line.spans.iter().map(|s| s.content.to_string()).collect();
            assert!(
                line.width() <= width as usize,
                "{width}: {} cells: {text}",
                line.width()
            );
            assert!(text.trim_end().ends_with("?  all keys"), "{width}: {text}");
        }
        let text: String = footer_line(&app, 100)
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect();
        assert!(
            text.contains(" r  reply ")
                && text.contains(" t  ticket ")
                && !text.contains("priority down"),
            "{text}"
        );
        let wide: String = footer_line(&app, 200)
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect();
        assert!(
            wide.contains(" R  poll ") && wide.contains(" j/k  move "),
            "{wide}"
        );
    }
}

#[cfg(test)]
mod help_sheet_tests {
    use ratatui::{
        Terminal,
        backend::TestBackend,
        crossterm::event::{KeyCode, KeyEvent, KeyModifiers},
    };

    use super::*;
    use crate::model::Task;

    fn task(id: &str, state: &str, repo: bool) -> Task {
        let repo = if repo { "\"/r/app\"" } else { "null" };
        let waiting = state.starts_with("awaiting");
        serde_json::from_str(&format!(
            r#"{{"id":"{id}","title":"Login page","description":"","criteria":[],
            "repoPath":{repo},"branch":null,"worktreePath":null,"state":"{state}","column":"Approved",
            "waitingOnYou":{waiting},"running":false,"queued":false,
            "retries":{{"verify":0,"e2e":0,"ci":0,"total":0}},"resumeTo":null,"reason":null,
            "createdAt":"2026-10-22T23:24:22.089Z","updatedAt":"2026-10-22T23:24:22.089Z"}}"#
        ))
        .unwrap()
    }

    fn app_with(state: &str, repo: bool) -> App {
        let mut app = App::new(crate::testkit::dead_machine());
        app.tasks = vec![task("a1b2c3d4e5f6", state, repo)];
        app.focus = app.tasks[0].column_index();
        app.toast = None;
        app
    }

    /// The whole app, as the user sees it.
    fn screen(app: &App, width: u16, height: u16) -> Vec<String> {
        let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
        terminal.draw(|f| draw(f, app)).unwrap();
        let buffer = terminal.backend().buffer().clone();
        (0..height)
            .map(|y| {
                (0..width)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect()
            })
            .collect()
    }

    fn press(app: &mut App, code: KeyCode) {
        app.handle_key(KeyEvent::from(code));
    }

    fn footer(app: &App) -> String {
        footer_line(app, 200)
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect()
    }

    #[test]
    fn the_sheet_names_the_ticket_and_its_state_and_dims_what_does_not_apply() {
        let mut app = app_with("awaiting_approval", true);
        press(&mut app, KeyCode::Char('?'));
        press(&mut app, KeyCode::Char('?'));
        let text = screen(&app, 120, 40).join("\n");
        assert!(
            text.contains(" Keys · ticket #a1b2c3d4 Login page · approve plan "),
            "{text}"
        );
        assert!(text.contains("/ search"), "{text}");
        assert!(
            text.contains("a         open to approve") || text.contains("a    open to approve"),
            "the gate's a, bright: {text}"
        );
        assert!(
            text.contains("(not at the ship gate)"),
            "x S dim with its reason: {text}"
        );
        assert!(text.contains("(no memory review waiting)"), "{text}");
        assert!(
            !text.contains("approve the setup") && !text.contains("a    start"),
            "the other a meanings are hidden: {text}"
        );
        assert!(
            text.contains("h l  j k  gg  G  1-8  tab shift+tab  ] [  enter"),
            "Move folds to a strip: {text}"
        );
        assert!(
            text.contains("enter runs · esc closes · ? long form"),
            "{text}"
        );
        for heading in [
            "Gate",
            "Ticket",
            "Move",
            "Filter & order",
            "Views",
            "Marks & bulk",
            "App",
            "Commands (type after :)",
        ] {
            assert!(text.contains(heading), "heading {heading}: {text}");
        }
        press(&mut app, KeyCode::Char('?'));
        let long = screen(&app, 120, 50).join("\n");
        assert!(
            long.contains("previous / next column") && !long.contains("h l  j k"),
            "the long form has rows: {long}"
        );
        assert!(long.contains("? short form"), "{long}");
    }

    #[test]
    fn the_sheet_is_two_columns_from_100_and_one_below_and_the_popup_folds_the_board() {
        let mut app = app_with("draft", false);
        press(&mut app, KeyCode::Char('?'));
        press(&mut app, KeyCode::Char('?'));
        let wide = screen(&app, 120, 50);
        let col = |rows: &[String], needle: &str| {
            rows.iter()
                .find_map(|r| r.find(needle).map(|i| r[..i].chars().count()))
        };
        assert!(
            col(&wide, "Gate").unwrap() + 20 < col(&wide, "Commands (type after :)").unwrap(),
            "Commands sits in the right column: {}",
            wide.join("\n")
        );
        let narrow = screen(&app, 90, 60);
        assert_eq!(
            col(&narrow, "Gate"),
            col(&narrow, "Commands (type after :)"),
            "one column under 100: {}",
            narrow.join("\n")
        );
        assert!(
            narrow
                .join("\n")
                .contains(" Keys · ticket #a1b2c3d4 Login page · intake ")
        );
        press(&mut app, KeyCode::Esc);
        app.mode = Mode::Detail("a1b2c3d4e5f6".into());
        press(&mut app, KeyCode::Char('?'));
        let text = screen(&app, 120, 50).join("\n");
        assert!(
            text.contains("▸ board keys: "),
            "the layer under the popup folds to one line: {text}"
        );
        assert!(
            text.contains("S         (not at the ship gate)")
                || text.contains("(not at the ship gate)"),
            "{text}"
        );
    }

    #[test]
    fn search_lists_other_views_keys_with_where_they_live() {
        let mut app = app_with("draft", true);
        press(&mut app, KeyCode::Char('?'));
        press(&mut app, KeyCode::Char('/'));
        for ch in "poll".chars() {
            press(&mut app, KeyCode::Char(ch));
        }
        let text = screen(&app, 120, 40).join("\n");
        assert!(text.contains(" poll▏"), "{text}");
        assert!(
            text.contains("poll GitHub now") && text.contains("in Pulls"),
            "{text}"
        );
        assert!(
            text.contains("poll Slack now") && text.contains("in Slack"),
            "{text}"
        );
        assert!(
            !text.contains("Commands (type after :)"),
            "a search is one flat section: {text}"
        );
    }

    #[test]
    fn the_cursor_stays_in_view_and_the_footer_counts_rows() {
        let mut app = app_with("awaiting_approval", true);
        press(&mut app, KeyCode::Char('?'));
        press(&mut app, KeyCode::Char('?'));
        let top = screen(&app, 80, 24);
        assert!(top[23].contains("22/"), "{}", top[23]);
        for _ in 0..500 {
            press(&mut app, KeyCode::Char('j'));
        }
        let last = screen(&app, 80, 24);
        assert_ne!(last, top);
        assert!(
            last.join("\n").contains(":help"),
            "the last rows show: {}",
            last.join("\n")
        );
        let total = last[23]
            .split('/')
            .next_back()
            .and_then(|t| t.split_whitespace().next())
            .and_then(|n| n.parse::<usize>().ok())
            .unwrap();
        assert!(
            last[23].contains(&format!("{total}/{total}")),
            "{}",
            last[23]
        );
        for _ in 0..500 {
            press(&mut app, KeyCode::Char('k'));
        }
        assert_eq!(screen(&app, 80, 24), top, "back at the top");
        press(&mut app, KeyCode::Char('j'));
        press(&mut app, KeyCode::Char('j'));
        assert_eq!(
            screen(&app, 80, 24)[1..23],
            top[1..23],
            "two rows down still fits the first page"
        );
        app.handle_key(KeyEvent::new(KeyCode::Char('d'), KeyModifiers::CONTROL));
        assert!(matches!(app.mode, Mode::Help { .. }));
    }

    #[test]
    fn growing_the_terminal_pulls_a_scrolled_sheet_back_to_the_top() {
        let mut app = app_with("awaiting_approval", true);
        press(&mut app, KeyCode::Char('?'));
        press(&mut app, KeyCode::Char('?'));
        let top = screen(&app, 80, 24);
        for _ in 0..30 {
            press(&mut app, KeyCode::Char('j'));
        }
        assert_ne!(screen(&app, 80, 24), top, "scrolled at 80x24");
        let wide = screen(&app, 200, 60).join("\n");
        assert!(
            wide.contains("Commands (type after :)") && wide.contains("Gate"),
            "everything fits at 200x60: {wide}"
        );
        for _ in 0..40 {
            press(&mut app, KeyCode::Char('k'));
        }
        assert_eq!(
            screen(&app, 80, 24),
            top,
            "back at 80x24 the sheet starts at the top again"
        );
    }

    #[test]
    fn every_view_draws_its_sheet_at_any_size_without_panicking() {
        for (w, h) in [
            (1, 1),
            (6, 3),
            (10, 4),
            (20, 6),
            (80, 24),
            (120, 40),
            (200, 50),
        ] {
            let mut app = app_with("awaiting_ship", true);
            press(&mut app, KeyCode::Char('?'));
            assert_eq!(screen(&app, w, h).len(), usize::from(h));
            press(&mut app, KeyCode::Esc);
            type Toggle = fn(&mut App);
            let views: [(Toggle, Toggle); 6] = [
                (
                    |a| a.floor = Some(FloorState::default()),
                    |a| a.floor = None,
                ),
                (
                    |a| a.inbox = Some(InboxState::default()),
                    |a| a.inbox = None,
                ),
                (
                    |a| a.digest = Some(DigestState::default()),
                    |a| a.digest = None,
                ),
                (
                    |a| a.pulls = Some(PullsState::default()),
                    |a| a.pulls = None,
                ),
                (
                    |a| a.slack = Some(SlackState::default()),
                    |a| a.slack = None,
                ),
                (
                    |a| {
                        a.slack = Some(SlackState {
                            watches: Some(Default::default()),
                            ..Default::default()
                        })
                    },
                    |a| a.slack = None,
                ),
            ];
            for (open, close) in views {
                open(&mut app);
                press(&mut app, KeyCode::Char('?'));
                assert!(matches!(app.mode, Mode::Help { .. }));
                for _ in 0..3 {
                    press(&mut app, KeyCode::Char('j'));
                    assert_eq!(screen(&app, w, h).len(), usize::from(h));
                }
                press(&mut app, KeyCode::Esc);
                assert!(matches!(app.mode, Mode::Normal));
                close(&mut app);
            }
            app.mode = Mode::Detail("a1b2c3d4e5f6".to_string());
            press(&mut app, KeyCode::Char('?'));
            assert_eq!(screen(&app, w, h).len(), usize::from(h));
            press(&mut app, KeyCode::Esc);
            assert!(matches!(&app.mode, Mode::Detail(id) if id == "a1b2c3d4e5f6"));
        }
    }

    #[test]
    fn floor_and_digest_stay_open_after_closing_help_and_the_sheet_draws_over_them() {
        let mut app = App::new(crate::testkit::dead_machine());
        app.floor = Some(FloorState::default());
        press(&mut app, KeyCode::Char('?'));
        assert!(matches!(
            app.mode,
            Mode::Help {
                scope: Scope::Floor,
                ..
            }
        ));
        let text = screen(&app, 120, 40).join("\n");
        assert!(
            text.contains(" Keys · Floor ") && text.contains("refresh the numbers"),
            "a small group reads as rows: {text}"
        );
        press(&mut app, KeyCode::Esc);
        assert!(app.floor.is_some() && matches!(app.mode, Mode::Normal));
        app.floor = None;

        app.digest = Some(DigestState::default());
        press(&mut app, KeyCode::Char('?'));
        assert!(matches!(
            app.mode,
            Mode::Help {
                scope: Scope::Digest,
                ..
            }
        ));
        assert!(screen(&app, 120, 40).join("\n").contains(" Keys · Digest "));
        press(&mut app, KeyCode::Esc);
        assert!(app.digest.is_some() && matches!(app.mode, Mode::Normal));
    }

    #[test]
    fn the_footer_is_a_few_short_words_per_view() {
        let board = footer(&app_with("awaiting_approval", true));
        assert!(board.starts_with("  a  open to approve   r  send back   N  reject   e  edit   enter  open task   x  actions   /  filter   q  quit   tab  next to do   n  new"), "{board}");
        assert!(board.trim_end().ends_with("?  all keys"), "{board}");
        let mut quiet = app_with("implementing", false);
        quiet.tasks[0].waiting_on_you = false;
        assert!(
            !footer(&quiet).contains("next to do"),
            "the jump key is offered only while a card needs you"
        );
        let mut pulls = App::new(crate::testkit::dead_machine());
        pulls.pulls = Some(PullsState::default());
        pulls.toast = None;
        let line = footer(&pulls);
        assert!(
            line.contains(" R  poll ") && !line.contains(" m  merge "),
            "no PR selected: only the keys that work are offered: {line}"
        );
        let mut floor = App::new(crate::testkit::dead_machine());
        floor.floor = Some(FloorState::default());
        floor.toast = None;
        assert!(
            footer(&floor).contains(" R  refresh ") && !footer(&floor).contains(" r  refresh "),
            "{}",
            footer(&floor)
        );
        let mut help = app_with("draft", true);
        press(&mut help, KeyCode::Char('?'));
        let line = footer(&help);
        assert!(
            line.contains(" enter  run the row's key ")
                && line.contains(" /  search every view's keys "),
            "{line}"
        );
    }

    #[test]
    fn the_reason_pickers_footers_count_their_real_reasons() {
        let mut app = app_with("awaiting_approval", true);
        app.mode = Mode::ArchiveReason {
            id: "a1b2c3d4e5f6".into(),
            cursor: 0,
        };
        assert!(footer(&app).contains(" j/k 1-7  pick "), "{}", footer(&app));
        app.mode = Mode::EscalationReason {
            id: "a1b2c3d4e5f6".into(),
            cursor: 0,
        };
        assert!(footer(&app).contains(" j/k 1-6  pick "), "{}", footer(&app));
    }

    #[test]
    fn the_hidden_columns_indicator_keeps_its_place_and_the_offline_message_is_cut_with_an_ellipsis()
     {
        let mut app = app_with("awaiting_approval", true);
        app.online = false;
        app.offline_reason = "connection refused while reaching the machine".into();
        let row = screen(&app, 110, 24)[0].clone();
        let note = board_note(&app, 110)
            .expect("110 columns hide some")
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect::<String>();
        assert!(
            row.trim_end().ends_with(note.trim_end()),
            "the indicator is whole at the right: {row}"
        );
        assert!(
            row.contains("…")
                && row.contains("Luna TUI")
                && row.contains("1 need you")
                && row.contains("machine"),
            "the offline text is what is shortened, the count stays: {row}"
        );
        let before_note = row.trim_end().strip_suffix(note.trim_end()).unwrap();
        assert!(
            before_note.trim_end().ends_with('…'),
            "cut at the edge of the indicator, not clipped under it: {row}"
        );
    }

    #[test]
    fn the_which_key_strip_replaces_the_footer_after_the_delay() {
        let mut app = app_with("draft", true);
        press(&mut app, KeyCode::Char('g'));
        assert!(!footer(&app).contains("▸"), "{}", footer(&app));
        app.age_prefix();
        let line = footer(&app);
        assert!(line.starts_with(" g ▸ "), "{line}");
        assert!(
            line.contains(" g first ticket in the column")
                && line.contains(" s order columns by stage")
                && line.ends_with("esc"),
            "{line}"
        );
        press(&mut app, KeyCode::Char('s'));
        press(&mut app, KeyCode::Char('z'));
        app.age_prefix();
        assert!(
            footer(&app).contains(" c fold the focused column"),
            "{}",
            footer(&app)
        );
    }

    #[test]
    fn the_editors_title_carries_the_mode_key_line() {
        let mut app = app_with("draft", true);
        press(&mut app, KeyCode::Char('e'));
        assert!(matches!(app.mode, Mode::EditTicket { .. }));
        let text = screen(&app, 140, 40).join("\n");
        assert!(
            text.contains(
                "· normal · i a o insert · dd x delete · u ^r undo · ctrl+s save · esc q cancel"
            ),
            "{text}"
        );
        press(&mut app, KeyCode::Char('i'));
        let text = screen(&app, 140, 40).join("\n");
        assert!(
            text.contains("· insert · esc normal · ctrl+s save") && !text.contains("dd x delete"),
            "{text}"
        );
        let line = footer(&app);
        assert!(
            line.contains(" esc  normal ") && line.contains(" ctrl+s  save "),
            "{line}"
        );
    }

    #[test]
    fn the_colon_prompt_lists_completions_and_the_picked_one_is_marked() {
        let mut app = app_with("draft", true);
        press(&mut app, KeyCode::Char(':'));
        press(&mut app, KeyCode::Char('f'));
        let text = screen(&app, 100, 24).join("\n");
        assert!(
            text.contains(":filter") && text.contains(":fold") && text.contains(":floor"),
            "{text}"
        );
        assert!(
            text.contains("filter: title, #id or repo (bare clears)"),
            "{text}"
        );
        press(&mut app, KeyCode::Tab);
        press(&mut app, KeyCode::Tab);
        let text = screen(&app, 100, 24).join("\n");
        assert!(text.contains("▌ :fold"), "{text}");
        press(&mut app, KeyCode::Esc);
        press(&mut app, KeyCode::Char(':'));
        let text = screen(&app, 100, 24);
        let listed = text.iter().filter(|r| r.contains("   :")).count();
        assert!(
            listed <= 7 && text.join("\n").contains("more"),
            "six at most, then a count: {}",
            text.join("\n")
        );
    }

    #[test]
    fn the_ticket_menu_lists_the_registry_rows_dim_with_reasons() {
        let mut app = app_with("awaiting_approval", true);
        press(&mut app, KeyCode::Char('x'));
        let text = screen(&app, 100, 40).join("\n");
        assert!(text.contains(" #a1b2c3d4 Login page "), "{text}");
        assert!(
            text.contains("P   resume every ticket paused on the limit"),
            "{text}"
        );
        assert!(
            text.contains("S   ship: approve and open the PR")
                && text.contains("↳ not at the ship gate"),
            "{text}"
        );
        assert!(
            text.contains("a   open to approve") && text.contains("R   set the repo"),
            "{text}"
        );
        assert!(
            text.contains("↳ has a repo; x or :repo <name> replaces it"),
            "{text}"
        );
        press(&mut app, KeyCode::Char('a'));
        assert!(
            matches!(app.mode, Mode::Detail(_)),
            "a at a gate opens the task, as on the board"
        );
    }

    fn split_task(id: &str, title: &str, extra: &str) -> Task {
        serde_json::from_str(&format!(
            r#"{{"id":"{id}-0000-4000-8000-000000000000","title":"{title}","description":"","criteria":[],
            "repoPath":"/r/app","branch":null,"worktreePath":null,"state":"draft","column":"Intake",
            "waitingOnYou":false,"running":false,"queued":false,
            "retries":{{"verify":0,"e2e":0,"ci":0,"total":0}},"resumeTo":null,"reason":null,{extra}
            "createdAt":"2026-10-22T23:24:22.089Z","updatedAt":"2026-10-22T23:24:22.089Z"}}"#
        ))
        .unwrap()
    }

    fn drawn(app: &App, width: u16, height: u16) -> String {
        let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
        terminal.draw(|f| draw(f, app)).unwrap();
        let buffer = terminal.backend().buffer().clone();
        let rows: Vec<String> = (0..height)
            .map(|y| {
                (0..width)
                    .map(|x| buffer[(x, y)].symbol().to_string())
                    .collect()
            })
            .collect();
        rows.join("\n")
    }

    // @scenario:S1
    #[test]
    fn a_split_origin_names_its_children_and_a_child_names_its_origin_by_title() {
        let origin = split_task(
            "aaaaaaaa",
            "Export everything",
            r#""archiveReason":"split","splitInto":["bbbbbbbb-0000-4000-8000-000000000000","cccccccc-0000-4000-8000-000000000000"],"#,
        );
        let one = split_task(
            "bbbbbbbb",
            "Export CSV rows",
            r#""splitFrom":"aaaaaaaa-0000-4000-8000-000000000000","splitPart":{"n":1,"of":2},"#,
        );
        let two = split_task(
            "cccccccc",
            "Export JSON rows",
            r#""splitFrom":"aaaaaaaa-0000-4000-8000-000000000000","splitPart":{"n":2,"of":2},"#,
        );
        let mut app = App::new(crate::testkit::dead_machine());
        app.tasks = vec![origin.clone(), one.clone(), two];
        app.mode = Mode::Detail(origin.id.clone());
        let text = drawn(&app, 160, 50);
        assert!(
            text.contains("Export CSV rows") && text.contains("Export JSON rows"),
            "{text}"
        );
        app.mode = Mode::Detail(one.id.clone());
        let text = drawn(&app, 160, 50);
        assert!(text.contains("Export everything"), "{text}");
    }

    // @scenario:S2
    #[test]
    fn a_cozy_card_row_says_which_part_it_is() {
        let task = split_task(
            "abcdef12",
            "Login page",
            r#""splitFrom":"aaaaaaaa-0000-4000-8000-000000000000","splitPart":{"n":2,"of":3},"#,
        );
        let text = card_lines(&task, None, false, false, Density::Cozy, 60)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains("part 2/3"), "{text}");
    }

    // @scenario:S3
    #[test]
    fn a_comfortable_card_row_says_which_part_it_is() {
        let task = split_task(
            "abcdef12",
            "Login page",
            r#""splitFrom":"aaaaaaaa-0000-4000-8000-000000000000","splitPart":{"n":2,"of":3},"#,
        );
        let text = card_lines(&task, None, false, false, Density::Comfortable, 60)
            .iter()
            .map(|l| l.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains("part 2/3"), "{text}");
    }

    // @scenario:S10
    #[test]
    fn a_split_card_keeps_its_title_and_id_rows_and_a_plain_card_has_no_part_marker() {
        let task = split_task(
            "abcdef12",
            "Login page",
            r#""splitFrom":"aaaaaaaa-0000-4000-8000-000000000000","splitPart":{"n":2,"of":3},"#,
        );
        let lines: Vec<String> = card_lines(&task, None, false, false, Density::Cozy, 60)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert!(
            lines[0].contains("Login page") && lines.iter().any(|l| l.contains("#abcdef12")),
            "{lines:?}"
        );
        assert!(lines.iter().any(|l| l.contains("part 2/3")), "{lines:?}");
        let plain = split_task("abcdef12", "Login page", "");
        let lines: Vec<String> = card_lines(&plain, None, false, false, Density::Cozy, 60)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert!(!lines.iter().any(|l| l.contains("part ")), "{lines:?}");
    }

    #[test]
    fn every_view_footer_comes_from_the_registry_fits_and_ends_with_the_help_hint() {
        use crate::{
            app::FloorState, backlog::BacklogState, digest::DigestState, economy::EconomyState,
            inbox::InboxState, tickets::TicketsState,
        };
        let board = || app_with("awaiting_approval", true);
        let views: Vec<(&str, App)> = vec![
            ("board", board()),
            ("floor", {
                let mut a = board();
                a.floor = Some(FloorState::default());
                a
            }),
            ("inbox", {
                let mut a = board();
                a.inbox = Some(InboxState::default());
                a
            }),
            ("digest", {
                let mut a = board();
                a.digest = Some(DigestState { cursor: 0 });
                a
            }),
            ("pulls", {
                let mut a = board();
                a.pulls = Some(PullsState::default());
                a
            }),
            ("backlog", {
                let mut a = board();
                a.backlog = Some(BacklogState { cursor: 0 });
                a
            }),
            ("economy", {
                let mut a = board();
                a.economy = Some(EconomyState {
                    repo: "/repo".into(),
                    cursor: 0,
                });
                a
            }),
            ("tickets", {
                let mut a = board();
                a.tickets = Some(TicketsState { cursor: 0 });
                a
            }),
            ("compliance", {
                let mut a = board();
                a.compliance = Some(crate::compliance::ComplianceState::default());
                a
            }),
            ("slack", {
                let mut a = board();
                a.slack = Some(crate::slack::SlackState::default());
                a
            }),
        ];
        for (name, app) in &views {
            for width in [30u16, 50, 80, 100, 140, 200] {
                let line = footer_line(app, width);
                let text: String = line.spans.iter().map(|s| s.content.to_string()).collect();
                assert!(
                    line.width() <= width as usize,
                    "{name} at {width}: {} cells: {text}",
                    line.width()
                );
                assert!(
                    text.contains("?  all keys") || width < 40,
                    "{name} at {width}: {text}"
                );
            }
            // Only keys that work: the first hint is the heaviest `On` binding of the scope.
            let scope = keys::active_scope(app);
            let first = keys::view_footer(app, scope);
            assert!(
                !first.is_empty() && first.iter().all(|(k, _)| k != "?"),
                "{name}: {first:?}"
            );
        }
        let text: String = footer_line(&views[0].1, 80)
            .spans
            .iter()
            .map(|s| s.content.to_string())
            .collect();
        assert!(
            text.starts_with("  a  open to approve   r  send back")
                && text.trim_end().ends_with("?  all keys"),
            "{text}"
        );
    }

    // The task view's footer: the keys that work on this card, cut to the width, ending with the help hint.
    mod task_view_footer {
        use super::*;
        use crate::testkit::{escalated_app, plan_gate_app, running_build_app, ship_stage_app};

        /// The fixture cards, with the "machine offline" toast of the test run cleared (a toast replaces the footer).
        fn quiet(mut app: App) -> App {
            app.toast = None;
            app
        }

        fn line(app: &App, width: u16) -> (String, usize) {
            let line = footer_line(app, width);
            (
                line.spans.iter().map(|s| s.content.to_string()).collect(),
                line.width(),
            )
        }

        #[test]
        fn the_footer_never_exceeds_the_width_and_ends_with_the_help_hint() {
            for app in [
                plan_gate_app(),
                running_build_app(),
                escalated_app(),
                ship_stage_app(),
            ]
            .map(quiet)
            {
                for width in [80, 100, 120, 200] {
                    let (text, cells) = line(&app, width);
                    assert!(cells <= width as usize, "{cells} cells in {width}: {text}");
                    assert!(
                        text.trim_end().ends_with("esc  back") && text.contains("?  all keys"),
                        "{width}: {text}"
                    );
                }
            }
        }

        #[test]
        fn a_wider_terminal_shows_more_keys_and_a_narrow_one_drops_the_lowest_priority_first() {
            let app = quiet(plan_gate_app());
            let (wide, _) = line(&app, 200);
            let (narrow, _) = line(&app, 60);
            for want in [
                "a  approve",
                "r  send back",
                "e  edit",
                "h/l  section",
                "j/k  scroll",
                "^d/^u  page",
            ] {
                assert!(wide.contains(want), "{want}: {wide}");
            }
            assert!(
                narrow.contains("a  approve") && !narrow.contains("^d/^u"),
                "{narrow}"
            );
            assert!(narrow.len() < wide.len());
        }

        #[test]
        fn a_running_card_footer_offers_no_gate_key_and_the_footer_repeats_the_bar_s_actions() {
            let (running, _) = line(&quiet(running_build_app()), 200);
            for banned in ["advance", "send back", "edit", "approve", "reject"] {
                assert!(!running.contains(banned), "{banned}: {running}");
            }
            let app = quiet(plan_gate_app());
            let (footer, _) = line(&app, 200);
            for (key, label) in crate::keys::card_actions(&app) {
                assert!(
                    footer.contains(&format!(" {key} ")) && footer.contains(&label),
                    "the bar's {key} {label} is in the footer: {footer}"
                );
            }
        }

        #[test]
        fn j_k_pick_where_a_section_has_rows() {
            let mut app = quiet(escalated_app());
            app.detail_section = crate::detail::Section::Runs;
            let (text, _) = line(&app, 200);
            assert!(
                text.contains("j/k  pick") && text.contains("J/K  scroll"),
                "{text}"
            );
        }
    }
}

#[cfg(test)]
mod board_tests {
    use super::*;
    use crate::testkit::{self, full_board_app, render};
    use ratatui::{Terminal, backend::TestBackend};

    fn app_at(focus: usize) -> App {
        let mut app = full_board_app();
        app.folded.clear();
        app.focus = focus;
        app
    }

    fn header(screen: &str) -> &str {
        screen.lines().next().unwrap_or("")
    }

    fn names(columns: &[usize]) -> Vec<&'static str> {
        columns.iter().map(|&c| COLUMNS[c]).collect()
    }

    #[test]
    fn at_200_columns_all_eight_show_with_two_line_titles_and_no_indicator() {
        let mut app = app_at(0);
        let screen = render(&mut app, 200, 50);
        for name in COLUMNS {
            assert!(
                screen.contains(&format!(" {name} ")),
                "{name} missing in\n{screen}"
            );
        }
        assert!(
            !header(&screen).contains('→') && !header(&screen).contains('←'),
            "{}",
            header(&screen)
        );
        let lines: Vec<&str> = screen.lines().collect();
        let first = lines
            .iter()
            .position(|l| l.contains("Add CSV export to"))
            .expect("the plan card's first title line");
        assert!(
            lines[first + 1].contains("reports"),
            "the title wraps to a second line: {}",
            lines[first + 1]
        );
        let long = lines
            .iter()
            .position(|l| l.contains("Retry failed"))
            .expect("the long title");
        assert!(
            lines[long + 1].contains('…'),
            "a title past two lines ends in an ellipsis: {}",
            lines[long + 1]
        );
    }

    #[test]
    fn at_200_columns_each_column_takes_a_share_and_none_passes_the_cap() {
        let app = app_at(0);
        let layout = board_layout(&app, 200);
        assert_eq!(layout.slots.len(), 8);
        assert!(
            layout
                .slots
                .iter()
                .all(|s| s.full && (MIN_COLUMN_WIDTH..=MAX_COLUMN_WIDTH).contains(&s.width))
        );
        assert_eq!(
            layout.slots.iter().map(|s| s.width).sum::<u16>(),
            200,
            "an uneven width is shared out, not left over"
        );
        let wide = board_layout(&app, 400);
        assert!(
            wide.slots.iter().all(|s| s.width == MAX_COLUMN_WIDTH),
            "the cap holds on a very wide screen"
        );
    }

    #[test]
    fn done_narrows_to_its_header_and_count_before_any_other_column_changes() {
        let app = app_at(0);
        let layout = board_layout(&app, 156);
        let done = COLUMNS.len() - 1;
        assert!(layout.hidden().is_empty(), "{:?}", names(&layout.hidden()));
        assert_eq!(
            layout
                .slots
                .iter()
                .filter(|s| !s.full)
                .map(|s| s.column)
                .collect::<Vec<_>>(),
            vec![done],
            "only Done narrows"
        );
        let mut app = app_at(0);
        let screen = render(&mut app, 156, 40);
        assert!(
            screen.contains(" Done 4 "),
            "Done keeps its header and count: {screen}"
        );
        assert!(
            header(&screen).contains("→ Done 4"),
            "the header names what is collapsed: {}",
            header(&screen)
        );
    }

    #[test]
    fn at_120_columns_every_column_is_drawn_or_named_and_the_one_that_needs_you_is_drawn() {
        let mut app = app_at(0);
        let screen = render(&mut app, 120, 40);
        let layout = board_layout(&app, 120);
        let head = header(&screen);
        for (column, name) in COLUMNS.iter().enumerate() {
            let drawn = layout.slots.iter().any(|s| s.column == column);
            assert!(
                drawn || head.contains(name),
                "{name} is neither drawn nor named: {head}"
            );
        }
        assert!(
            layout
                .slots
                .iter()
                .any(|s| COLUMNS[s.column] == "Ship" && s.full),
            "Ship waits on you, so it stays full"
        );
        assert!(screen.contains("Rate limit"), "{screen}");
        assert!(
            head.contains("Evidence 1") && head.contains("Done 4"),
            "the columns that dropped are counted: {head}"
        );
    }

    #[test]
    fn at_120_columns_with_the_cursor_far_right_the_far_left_columns_without_a_gate_are_what_drop()
    {
        let app = app_at(7);
        let layout = board_layout(&app, 120);
        assert!(
            layout.slots.iter().any(|s| s.column == 7 && s.full),
            "the focused column is full width"
        );
        assert_eq!(
            names(&layout.hidden()),
            vec!["Intake", "Triage"],
            "Plan and Build wait on you and stay"
        );
        let note = board_note(&app, 120)
            .expect("something is hidden")
            .to_string();
        assert_eq!(note, "← Intake 2 · Triage 1");
    }

    #[test]
    fn at_80_columns_the_focused_column_is_full_and_the_header_says_what_is_not() {
        let mut app = app_at(3);
        let screen = render(&mut app, 80, 24);
        let head = header(&screen);
        assert!(head.contains('↔'), "{head}");
        assert!(
            screen.contains(" Build ") && screen.contains("Retry failed"),
            "the focused column shows its cards: {screen}"
        );
        assert!(
            head.contains("Intake 2") && head.contains("Done 4"),
            "{head}"
        );
        let layout = board_layout(&app, 80);
        assert!(
            layout
                .slots
                .iter()
                .filter(|s| matches!(COLUMNS[s.column], "Plan" | "Build" | "Ship"))
                .all(|s| s.full),
            "the three that wait on you are full"
        );
        assert!(layout.slots.iter().map(|s| s.width).sum::<u16>() <= 80);
        let mut app = app_at(0);
        let screen = render(&mut app, 80, 24);
        assert!(
            header(&screen).contains("→") && screen.contains(" Intake "),
            "{screen}"
        );
    }

    #[test]
    fn the_cursor_entering_a_collapsed_or_hidden_column_makes_it_full() {
        for width in [80, 100, 120, 140] {
            for focus in 0..COLUMNS.len() {
                let app = app_at(focus);
                let layout = board_layout(&app, width);
                let slot = layout
                    .slots
                    .iter()
                    .find(|s| s.column == focus)
                    .unwrap_or_else(|| panic!("focus {focus} is not drawn at {width}"));
                assert!(slot.full, "focus {focus} at {width} is narrow");
            }
        }
    }

    #[test]
    fn empty_columns_collapse_before_any_column_drops() {
        let mut app = app_at(0);
        app.tasks
            .retain(|t| !matches!(t.column.as_str(), "Triage" | "Verify" | "Evidence"));
        let layout = board_layout(&app, 140);
        assert!(layout.hidden().is_empty(), "{:?}", names(&layout.hidden()));
        let narrow: Vec<&str> = layout
            .slots
            .iter()
            .filter(|s| !s.full)
            .map(|s| COLUMNS[s.column])
            .collect();
        assert_eq!(narrow, vec!["Triage", "Verify", "Evidence", "Done"]);
        let mut app = app_at(0);
        app.tasks
            .retain(|t| !matches!(t.column.as_str(), "Triage" | "Verify" | "Evidence"));
        let screen = render(&mut app, 140, 40);
        assert!(
            header(&screen).contains("Triage 0") && header(&screen).contains("Evidence 0"),
            "{}",
            header(&screen)
        );
    }

    #[test]
    fn a_card_that_needs_you_in_ship_is_visible_or_named_at_every_width() {
        for width in (60..=220).step_by(10) {
            for focus in 0..COLUMNS.len() {
                let mut app = app_at(focus);
                let screen = render(&mut app, width, 40);
                let named = header(&screen).contains("Ship 1 ⏸");
                assert!(
                    screen.contains(testkit::SHIP_STAGE_TITLE.split(' ').next().unwrap())
                        && screen.contains("Rate limit")
                        || named,
                    "width {width} focus {focus}:\n{screen}"
                );
            }
        }
    }

    #[test]
    fn a_title_that_needs_the_ellipsis_gets_one_and_a_short_one_does_not() {
        let app = full_board_app();
        let long = app
            .tasks
            .iter()
            .find(|t| t.title.starts_with("Retry failed"))
            .unwrap();
        let lines: Vec<String> = card_lines(long, None, false, false, Density::Cozy, 20)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert_eq!(lines.len(), 4, "two title lines, ids, status: {lines:?}");
        assert!(
            lines[1].ends_with('…') && lines[1].chars().count() <= 20,
            "{lines:?}"
        );
        assert!(
            lines.iter().all(|l| cells(l) <= 20),
            "nothing runs past the column: {lines:?}"
        );
        let short = app
            .tasks
            .iter()
            .find(|t| t.title.starts_with("Paginate"))
            .unwrap();
        let lines: Vec<String> = card_lines(short, None, false, false, Density::Cozy, 30)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert_eq!(
            lines.len(),
            3,
            "a title on one line takes no spare line: {lines:?}"
        );
        assert!(!lines.iter().any(|l| l.contains('…')), "{lines:?}");
        let compact: Vec<String> = card_lines(long, None, false, false, Density::Compact, 24)
            .iter()
            .map(|l| l.to_string())
            .collect();
        assert_eq!(compact.len(), 1);
        assert!(
            compact[0].contains('…') && cells(&compact[0]) <= 24,
            "{compact:?}"
        );
    }

    #[test]
    fn the_status_line_is_cut_with_an_ellipsis_never_mid_word() {
        let app = full_board_app();
        let task = app
            .tasks
            .iter()
            .find(|t| t.state == "awaiting_ship")
            .unwrap();
        let lines: Vec<String> = card_lines(task, None, false, false, Density::Cozy, 12)
            .iter()
            .map(|l| l.to_string())
            .collect();
        let status = lines.last().unwrap();
        assert!(status.ends_with('…') && cells(status) <= 12, "{status:?}");
        let ids = &lines[lines.len() - 2];
        assert!(cells(ids) <= 12 && ids.ends_with('…'), "{ids:?}");
    }

    #[test]
    fn the_selected_card_is_marked_by_a_gutter_arrow_and_a_background_not_by_the_repo_bar() {
        let mut app = app_at(0);
        let mut terminal = Terminal::new(TestBackend::new(200, 50)).unwrap();
        terminal.draw(|f| draw(f, &app)).unwrap();
        let buffer = terminal.backend().buffer().clone();
        let row = (0..50)
            .find(|&y| (0..200).any(|x| buffer[(x, y)].symbol() == "›"))
            .expect("a gutter arrow");
        let x = (0..200)
            .find(|&x| buffer[(x, row)].symbol() == "›")
            .unwrap();
        assert_eq!(
            buffer[(x + 2, row)].symbol(),
            "▌",
            "the repo bar still follows the gutter"
        );
        let highlighted = |cell: &ratatui::buffer::Cell| {
            cell.bg == selection_style().bg.unwrap_or(Color::Reset) && cell.bg != Color::Reset
                || cell.modifier.contains(Modifier::REVERSED)
        };
        let card_rows = (row..row + 3)
            .filter(|&y| highlighted(&buffer[(x + 4, y)]))
            .count();
        assert_eq!(card_rows, 3, "the selection covers every line of the card");
        assert_eq!(
            (0..200)
                .filter(|&x| buffer[(x, row)].symbol() == "›")
                .count(),
            1,
            "one selected card on the screen"
        );
        app.focus = 3;
    }

    #[test]
    fn a_click_on_a_card_selects_it_whatever_height_the_cards_above_have() {
        let mut app = app_at(0);
        render(&mut app, 200, 50);
        let rects = app.column_rects.borrow().clone();
        let (build, rect) = rects
            .iter()
            .find(|(c, _)| COLUMNS[*c] == "Build")
            .copied()
            .unwrap();
        let first_height = card_lines(
            &app.tasks[app.indices(build)[0]],
            None,
            false,
            false,
            app.density,
            usize::from(rect.width - 6),
        )
        .len();
        app.click(rect.x + 3, rect.y + 1 + first_height as u16);
        assert_eq!(app.focus, build);
        assert_eq!(
            app.selection[build], 1,
            "the second card, below a first one of {first_height} lines"
        );
    }

    /// Five Intake cards whose titles fit a 19-cell card unmarked and wrap once a mark or a dot is in front of them.
    fn intake_of_five() -> App {
        let mut app = app_at(0);
        app.tasks.retain(|t| t.column != "Intake");
        for (n, title) in [
            "Rotate signing key",
            "Rename the backlog",
            "Retire legacy code",
            "Rebuild the search",
            "Reword the readme!",
        ]
        .iter()
        .enumerate()
        {
            let json = testkit::task_json(
                &format!("i{n}aaaaaaaaaa"),
                title,
                "draft",
                "Intake",
                serde_json::json!({"repoPath": null}),
            );
            app.tasks.push(serde_json::from_value(json).unwrap());
        }
        app.folded.clear();
        app
    }

    /// Clicks the id row of every Intake card, as drawn, and returns which card each click selected.
    fn click_each_intake_card(app: &mut App) -> Vec<usize> {
        let intake_rect = |app: &App| {
            app.column_rects
                .borrow()
                .iter()
                .find(|(c, _)| COLUMNS[*c] == "Intake")
                .copied()
                .unwrap()
        };
        // A terminal on which the Intake column is 25 wide: cards of 19 cells.
        let width = (60..200).find(|&w| {
            render(app, w, 60);
            intake_rect(app).1.width == 25
        });
        let screen = render(
            app,
            width.expect("a width with a 25-wide Intake column"),
            60,
        );
        let (intake, rect) = intake_rect(app);
        let rows: Vec<&str> = screen.lines().collect();
        let mut picked = Vec::new();
        for n in 0..5 {
            let y = (rect.y..rect.bottom())
                .find(|&y| rows[usize::from(y)].contains(&format!("#i{n}aaaaaa")))
                .expect("the card's id row is on the screen");
            app.click(rect.x + 3, y);
            picked.push(app.selection[intake]);
        }
        picked
    }

    #[test]
    fn a_click_lands_on_the_card_under_the_pointer_below_marked_cards_that_wrap() {
        let mut app = intake_of_five();
        for n in 0..3 {
            app.marked.insert(format!("i{n}aaaaaaaaaa"));
        }
        assert_eq!(click_each_intake_card(&mut app), vec![0, 1, 2, 3, 4]);
    }

    #[test]
    fn a_click_lands_on_the_card_under_the_pointer_below_new_cards_that_wrap() {
        let mut app = intake_of_five();
        app.last_seen_secs = Some(1);
        for task in &mut app.tasks {
            task.updated_at = if ["i0", "i1", "i2"].iter().any(|p| task.id.starts_with(p)) {
                "2026-10-22T10:00:00.000Z".into()
            } else {
                "1970-01-01T00:00:00.000Z".into()
            };
        }
        assert_eq!(click_each_intake_card(&mut app), vec![0, 1, 2, 3, 4]);
    }

    #[test]
    fn a_click_in_a_column_scrolled_to_its_last_card_lands_on_the_card_drawn_there() {
        let mut app = intake_of_five();
        app.selection[0] = 4;
        let width = (60..200).find(|&w| {
            render(&mut app, w, 12);
            app.column_rects
                .borrow()
                .iter()
                .any(|(c, r)| COLUMNS[*c] == "Intake" && r.width == 25)
        });
        let screen = render(&mut app, width.unwrap(), 12);
        let rect = app
            .column_rects
            .borrow()
            .iter()
            .find(|(c, _)| COLUMNS[*c] == "Intake")
            .map(|(_, r)| *r)
            .unwrap();
        let y = (rect.y..rect.bottom())
            .find(|&y| {
                screen
                    .lines()
                    .nth(usize::from(y))
                    .is_some_and(|l| l.contains("#i4aaaaaa"))
            })
            .expect("the last card is in view");
        assert!(
            !screen.contains("#i0aaaaaa"),
            "the first card scrolled out of view"
        );
        app.selection[0] = 0;
        app.click(rect.x + 3, y);
        assert_eq!(app.selection[0], 4);
    }

    #[test]
    fn tab_visits_what_needs_you_in_pipeline_order_wraps_and_matches_the_header_count() {
        use ratatui::crossterm::event::{KeyCode, KeyEvent};
        let mut app = app_at(0);
        let key = |app: &mut App, code: KeyCode| {
            app.handle_key(KeyEvent::from(code));
            app.focus_task()
                .map(|t| t.title.clone())
                .unwrap_or_default()
        };
        assert_eq!(key(&mut app, KeyCode::Tab), testkit::PLAN_GATE_TITLE);
        assert_eq!(key(&mut app, KeyCode::Tab), testkit::ESCALATED_TITLE);
        assert_eq!(key(&mut app, KeyCode::Tab), testkit::SHIP_STAGE_TITLE);
        assert_eq!(
            key(&mut app, KeyCode::Tab),
            testkit::PLAN_GATE_TITLE,
            "wraps around"
        );
        assert_eq!(
            key(&mut app, KeyCode::BackTab),
            testkit::SHIP_STAGE_TITLE,
            "shift+tab goes back, wrapping"
        );
        assert_eq!(key(&mut app, KeyCode::BackTab), testkit::ESCALATED_TITLE);
        let stops = app.tasks.iter().filter(|t| t.look().needs_person()).count();
        app.online = true;
        let screen = render(&mut app, 200, 50);
        assert!(
            header(&screen).contains(&format!("{stops} need you")),
            "{}",
            header(&screen)
        );
        app.tasks.retain(|t| !t.look().needs_person());
        app.handle_key(KeyEvent::from(KeyCode::Tab));
        assert_eq!(
            app.toast.as_ref().map(|t| t.text.as_str()),
            Some("nothing needs you")
        );
    }
}

#[cfg(test)]
mod age_tests {
    #[test]
    fn a_long_status_is_cut_before_its_age_is_at_200_columns() {
        let mut app = crate::testkit::full_board_app();
        let screen = crate::testkit::render(&mut app, 200, 24);
        for status in ["approve", "implement", "choose", "verifying"] {
            let line = screen
                .lines()
                .find(|l| l.contains(status))
                .unwrap_or_else(|| panic!("{status}\n{screen}"));
            let cell: String = line
                .chars()
                .skip(
                    line.find(status)
                        .map(|b| line[..b].chars().count())
                        .unwrap()
                        - 2,
                )
                .take(22)
                .collect();
            assert!(
                cell.contains(" · ") && !cell.contains("·…"),
                "{status}: {cell:?}"
            );
        }
    }
}

#[cfg(test)]
mod header_tests {
    use crate::testkit::{full_board_app, render};

    #[test]
    fn at_80_columns_the_needs_you_count_stays_in_the_header_beside_the_hidden_columns_note() {
        let mut app = full_board_app();
        app.online = true;
        let stops = app.tasks.iter().filter(|t| t.look().needs_person()).count();
        for width in [80u16, 100, 120] {
            let screen = render(&mut app, width, 24);
            let header = screen.lines().next().unwrap();
            assert!(
                header.contains(&format!("{stops} need you")),
                "{width}: {header}"
            );
        }
        let wide = render(&mut app, 200, 24);
        assert!(
            wide.lines().next().unwrap().contains("tickets"),
            "with room the totals stay"
        );
    }

    #[test]
    fn offline_the_count_comes_before_the_reason_which_is_what_gets_cut() {
        let mut app = full_board_app();
        let stops = app.tasks.iter().filter(|t| t.look().needs_person()).count();
        let header = render(&mut app, 80, 24).lines().next().unwrap().to_string();
        assert!(
            header.contains(&format!("{stops} need you")) && header.contains("machine"),
            "{header}"
        );
    }
}

#[cfg(test)]
mod help_over_task_tests {
    use crate::testkit::{PLAN_GATE_TITLE, plan_gate_app, render};
    use ratatui::crossterm::event::{KeyCode, KeyEvent};

    #[test]
    fn the_key_sheet_opens_over_the_task_which_stays_on_screen_and_esc_returns_to_it() {
        let mut app = plan_gate_app();
        app.handle_key(KeyEvent::from(KeyCode::Char('?')));
        let screen = render(&mut app, 180, 50);
        assert!(screen.contains(" Keys"), "{screen}");
        assert!(
            screen.contains(PLAN_GATE_TITLE) && screen.contains("approve the plan?"),
            "the task is behind the sheet:\n{screen}"
        );
        app.handle_key(KeyEvent::from(KeyCode::Esc));
        assert!(
            matches!(&app.mode, crate::app::Mode::Detail(_)),
            "back in the task"
        );
    }
}
