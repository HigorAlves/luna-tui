import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Usage's Time card: estimated against actual by label, Intake's age, the CSV.
struct TimeInsightsTests {
    let today = "2026-10-21"
    var now: Date { Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 18))! }

    private func board() -> Board {
        var b = Board()
        b.projects = [BoardProject(name: "luna-notch")]
        func done(_ title: String, label: String?, estimate: Int, actual: Int, daysAgo: Int) -> BoardTask {
            var t = BoardTask(number: 0, title: title, columnId: BoardStage.done.rawValue, order: 1)
            t.labels = label.map { [$0] } ?? []; t.estimateMinutes = estimate; t.actualSeconds = actual * 60
            t.completedAt = now.addingTimeInterval(TimeInterval(-daysAgo * 86400)); t.day = BoardLogic.day(today, plus: -daysAgo)
            return t
        }
        var old = BoardTask(number: 0, title: "Buy printer ink", columnId: BoardStage.intake.rawValue, order: 1)
        old.createdAt = now.addingTimeInterval(-41 * 86400)
        var new = BoardTask(number: 0, title: "Sketch the widget", columnId: BoardStage.intake.rawValue, order: 2)
        new.createdAt = now.addingTimeInterval(-1 * 86400)
        b.tasks = [done("Plan spec", label: "Deep work", estimate: 90, actual: 102, daysAgo: 0),
                   done("Release notes, beta.4", label: "Release", estimate: 45, actual: 51, daysAgo: 1),
                   done("Old one", label: "Deep work", estimate: 60, actual: 60, daysAgo: 20), old, new]
        b.tasks[0].projectId = b.projects[0].id
        return b
    }

    @Test func aWeekByLabelWithHowCloseTheEstimatesWere() {
        let i = TimeInsights(board: board(), today: today, days: 7, now: now)
        #expect(i.done.map(\.title) == ["Plan spec", "Release notes, beta.4"], "the 20-day-old one is outside the week")
        #expect(i.byLabel.map(\.label) == ["Deep work", "Release"] && i.byLabel[0].actual == 102 && i.byLabel[0].estimated == 90)
        #expect(i.accuracyLine == "Work ran 13% over its estimates")
        #expect(i.intakeOldest?.title == "Buy printer ink" && Int(i.intakeAverageDays!.rounded()) == 21)
        #expect(TimeInsights(board: board(), today: today, days: 30, now: now).done.count == 3)
    }

    @Test func theCSVHasOneRowPerFinishedTaskQuotedWhereItMustBe() {
        let b = board()
        let csv = TimeInsights(board: b, today: today, days: 7, now: now).csv(board: b)
        let rows = csv.split(separator: "\n")
        #expect(rows.first == "title,project,labels,day,estimate_minutes,actual_minutes,completed")
        #expect(rows.count == 3 && rows[1].hasPrefix("Plan spec,luna-notch,Deep work,2026-10-21,90,102,"))
        #expect(rows[2].hasPrefix("\"Release notes, beta.4\",,Release,2026-10-20,45,51,"), "a comma is quoted")
    }

    @Test func upNextSaysWhatTheBoardHas() {
        let now = self.now.addingTimeInterval(-4 * 3600) // 14:00
        var i = UpNext.Inputs(now: now)
        i.inbox = (1, "Today tab layout", "Answer")
        i.planNow = PlanNow(taskId: UUID(), title: "Release notes", start: now, end: now.addingTimeInterval(45 * 60))
        i.leftToday = (4, 100)
        let lines = UpNext.lines(i)
        #expect(lines.map(\.text) == ["Today tab layout", "Release notes", "4 left today"])
        #expect(lines[0].destination == .inbox && lines[0].colorHex == BotState.approval.hex && lines[0].detail == "Inbox · Answer",
                "what needs you opens the Inbox, where it is acted on")
        i.inbox = (4, "Today tab layout", "Approve")
        #expect(UpNext.lines(i).first?.text == "4 need you" && UpNext.lines(i).first?.detail == "Inbox")
        i.inbox = (1, "Today tab layout", "Answer")
        #expect(lines[1].detail.hasPrefix("until ") && lines[1].destination == .plan)
        i.focusRemaining = "12:00"
        #expect(!UpNext.lines(i).contains { $0.text == "Release notes" }, "focus shows the timer, not the block too")
    }
}
