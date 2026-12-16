import SwiftUI
import LunaDesign

/// The coach in the notch, from Home's Monday line: what came back most this
/// week, a short lesson on the first of it, and three sentences to fix. No
/// streaks, no scores to keep up: "I know this one" stops a rule's count.
struct CoachIslandView: View {
    let coach: WritingCoach
    @Environment(IslandDrafts.self) private var drafts
    @Environment(WritingService.self) private var writing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let secondary = Color(hex: "#A3A5AC")
    private let well = Color.white.opacity(0.06)

    var body: some View {
        let week = coach.week()
        VStack(alignment: .leading, spacing: 8) {
            if drafts.drill.practising, let lesson = coach.lesson, !lesson.drills.isEmpty {
                drill(lesson)
            } else {
                summary(week)
                if let top = week.top.first { lessonCard(rule: top.rule) }
            }
        }
        .foregroundStyle(Color.white.opacity(0.94))
        .padding(.leading, IslandConst.contentLeading - 10)
        .padding(.trailing, 18)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: week.top.first?.rule) {
            guard let rule = week.top.first?.rule else { return }
            await coach.loadLesson(for: rule, model: writing.model,
                                   context: writing.context(for: rule))
        }
        .animation(Motion.fade(reduceMotion), value: drafts.drill)
    }

    // MARK: - The week

    private func summary(_ week: PatternTally.WeekSummary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(Self.headline(week)).font(.system(size: 12, weight: .semibold))
            if week.top.isEmpty {
                Text("Nothing has come back yet. Polish something with ⌃⌥W and the coach starts counting.")
                    .font(.system(size: 12)).foregroundStyle(secondary)
            }
            ForEach(Array(week.top.enumerated()), id: \.element.rule) { index, rule in
                HStack(spacing: 8) {
                    Text("\(index + 1)").font(.system(size: 11)).foregroundStyle(secondary).monospacedDigit()
                    Text(rule.rule.prefix(1).uppercased() + rule.rule.dropFirst()).font(.system(size: 12.5))
                    Spacer()
                    Text(rule.count == 1 ? "once" : "\(rule.count) times").font(.system(size: 11)).foregroundStyle(secondary)
                }
            }
        }
    }

    private func lessonCard(rule: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let lesson = coach.lesson, lesson.rule == rule {
                Text(lesson.title).font(.system(size: 12, weight: .semibold))
                Text(lesson.text).font(.system(size: 11.5)).foregroundStyle(secondary).lineLimit(3)
                HStack(spacing: 6) {
                    if !lesson.drills.isEmpty {
                        PrimaryButton(lesson.drills.count == 1 ? "Practise 1 sentence" : "Practise \(lesson.drills.count) sentences") {
                            drafts.drill = DrillDraft(practising: true)
                        }
                    }
                    SecondaryButton("I know this one") { coach.mute(rule) }
                }
                .padding(.top, 2)
            } else {
                HStack(spacing: 6) {
                    Text("Writing a short lesson").font(.system(size: 11.5)).foregroundStyle(secondary)
                    TypingDotsView(color: secondary)
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(well))
    }

    // MARK: - The drill

    private func drill(_ lesson: Lesson) -> some View {
        @Bindable var drafts = drafts
        let index = min(drafts.drill.index, lesson.drills.count - 1)
        let checked = drafts.drill.results.count > index
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(lesson.title) · \(index + 1) of \(lesson.drills.count)").font(.system(size: 11)).foregroundStyle(secondary)
            Text(lesson.drills[index]).font(.system(size: 13))
            TextField("Type it fixed, then ⏎", text: $drafts.drill.typed)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(7)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(well))
                .onSubmit { check(lesson, index) }
                .disabled(checked)
            if checked {
                let right = drafts.drill.results[index]
                Label(right ? "Right." : "Close: \(lesson.answers[index])",
                      systemImage: right ? "checkmark.circle.fill" : "arrow.uturn.backward.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(right ? Color(hex: "#4CC38A") : secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 6) {
                if checked {
                    PrimaryButton(index + 1 < lesson.drills.count ? "Next" : "Done") { next(lesson) }
                } else {
                    PrimaryButton("Check") { check(lesson, index) }
                }
                SecondaryButton("Stop") { drafts.drill = DrillDraft() }
            }
        }
    }

    private func check(_ lesson: Lesson, _ index: Int) {
        guard drafts.drill.results.count == index, lesson.answers.indices.contains(index) else { return }
        drafts.drill.results.append(DrillCheck.matches(answer: lesson.answers[index], typed: drafts.drill.typed))
    }

    private func next(_ lesson: Lesson) {
        if drafts.drill.index + 1 < lesson.drills.count {
            drafts.drill.index += 1
            drafts.drill.typed = ""
        } else {
            drafts.drill = DrillDraft()
        }
    }

    nonisolated static func headline(_ week: PatternTally.WeekSummary) -> String {
        var parts = ["Your writing week", week.fixesTaken == 1 ? "1 fix taken" : "\(week.fixesTaken) fixes taken"]
        let minutes = Int((week.secondsTalked / 60).rounded())
        if minutes > 0 { parts.append("\(minutes) min talked") }
        return parts.joined(separator: " · ")
    }
}
