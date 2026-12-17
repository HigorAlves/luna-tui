import SwiftUI
import LunaDesign

/// A take in the notch: listening, then the clean text to insert (Dictate),
/// or the take measured with a stronger version to say again (Practice).
struct SpeakIslandView: View {
    let speak: SpeakController
    @Environment(WritingController.self) private var writing
    @Environment(IslandState.self) private var islandState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let secondary = Color(hex: "#A3A5AC")
    private let well = Color.white.opacity(0.06)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch speak.phase {
            case .idle: idle
            case .listening: listening
            case .processing: processing
            case .dictated(let d): dictated(d)
            case .practiced(let p): practiced(p)
            case .failed(let message): failed(message)
            }
        }
        .foregroundStyle(Color.white.opacity(0.94))
        .padding(.leading, IslandConst.contentLeading - 10)
        .padding(.trailing, 18)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .localKeys { code, modifiers in handle(code, modifiers) }
        .onDisappear { if speak.phase != .listening && speak.phase != .processing { speak.close() } }
        .animation(Motion.fade(reduceMotion), value: speak.phase)
    }

    // MARK: - Phases

    private var idle: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(speak.readAloud == nil ? "Practice speaking" : "Read it aloud").font(.system(size: 14, weight: .bold))
            if let passage = speak.readAloud {
                Text(passage).font(.system(size: 12.5)).padding(8)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(well))
            } else {
                Text("Hold \(shortcut) and talk: a stand-up update, a pitch, an answer. Let go to see how it went.")
                    .font(.system(size: 12.5)).foregroundStyle(secondary)
            }
        }
    }

    private var listening: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(Color(hex: "#F2726B")).frame(width: 7, height: 7)
                Text(speak.mode == .practice ? "Listening · practice" : "Listening" + (speak.target?.localizedName.map { " · into \($0)" } ?? ""))
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                engineBadge
            }
            VoiceWave(level: speak.source.level)
                .frame(width: 186, height: 32)
                .accessibilityLabel("Listening")
            Text(speak.source.volatileText.isEmpty ? "Let go of \(shortcut) when you're done." : speak.source.volatileText)
                .font(.system(size: 12.5))
                .foregroundStyle(speak.source.volatileText.isEmpty ? secondary : .white)
                .lineLimit(3)
        }
    }

    private var processing: some View {
        HStack(spacing: 8) {
            Text(speak.mode == .practice ? "Listening back" : "Cleaning it up").font(.system(size: 13, weight: .semibold))
            TypingDotsView(color: secondary)
        }
    }

    private func dictated(_ d: SpeakController.Dictation) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(d.heard).font(.system(size: 11.5)).foregroundStyle(secondary).lineLimit(2)
            Text(d.text).font(.system(size: 13)).padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(well))
                .textSelection(.enabled)
            Text(Self.removedLine(fillers: d.fillers, repeats: d.repeats)).font(.system(size: 11)).foregroundStyle(secondary)
            HStack(spacing: 6) {
                PrimaryButton(Self.insertTitle) { Task { await writing.insertDictation() } }
                SecondaryButton("Copy") { writing.copySpoken() }
                SecondaryButton("More formal") { Task { await speak.makeFormal() } }
            }
        }
    }

    private func practiced(_ p: SpeakController.Practice) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                tile("\(p.metrics.wordsPerMinute)", "words/min · \(Self.paceLabel(p.metrics.pace))", warn: p.metrics.pace != .good)
                tile("\(p.metrics.fillerCount)", "fillers", warn: p.metrics.fillerCount > 2)
                tile(String(format: "%.1f s", p.metrics.longestPause), "longest pause", warn: p.metrics.longestPause > 2)
                tile("\(p.metrics.repeats)", "repeats", warn: p.metrics.repeats > 1)
            }
            if let passage = p.passage, let missed = p.missed {
                Text(Self.marked(passage, missed: missed)).font(.system(size: 12)).lineLimit(3)
            } else if !p.better.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Say it like this").font(.system(size: 11, weight: .semibold))
                    Text(p.better).font(.system(size: 12)).foregroundStyle(secondary).lineLimit(3)
                    if !p.tip.isEmpty { Text(p.tip).font(.system(size: 11)).foregroundStyle(secondary) }
                }
            }
            HStack(spacing: 6) {
                PrimaryButton("Say it again") { speak.again(readingAloud: false) }
                if !p.better.isEmpty { SecondaryButton("Read it aloud") { speak.again(readingAloud: true) } }
                SecondaryButton("Done") { speak.close(); writing.closeNotch?() }
            }
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "mic.slash").font(.system(size: 12.5))
            SecondaryButton("Close") { speak.close(); writing.closeNotch?() }
        }
    }

    // MARK: - Pieces

    private func tile(_ value: String, _ label: String, warn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 15, weight: .bold)).monospacedDigit()
                .foregroundStyle(warn ? Color(hex: "#E0A548") : .white)
            Text(label).font(.system(size: 9.5)).foregroundStyle(secondary).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(well))
    }

    private var engineBadge: some View {
        Label("On this Mac", systemImage: "cpu").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(secondary)
    }

    private var shortcut: String { islandState.writing.speakShortcut.display }

    private func handle(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        switch (code, speak.phase) {
        case (36, .dictated), (76, .dictated):
            Task { await writing.insertDictation() }
            return true
        case (8, .dictated) where modifiers.contains(.command), (8, .practiced) where modifiers.contains(.command):
            writing.copySpoken()
            return true
        default:
            return false
        }
    }

    nonisolated static func removedLine(fillers: Int, repeats: Int) -> String {
        var parts: [String] = []
        if fillers > 0 { parts.append(fillers == 1 ? "1 filler" : "\(fillers) fillers") }
        if repeats > 0 { parts.append(repeats == 1 ? "1 repeat" : "\(repeats) repeats") }
        return parts.isEmpty ? "Your words, punctuated" : parts.joined(separator: " and ") + " removed · your words kept"
    }

    nonisolated static func paceLabel(_ pace: SpeechMetrics.Pace) -> String {
        switch pace {
        case .slow: "slow"
        case .good: "good"
        case .fast: "fast"
        }
    }

    nonisolated static var insertTitle: String {
        #if APPSTORE
        "Copy"
        #else
        "Insert"
        #endif
    }

    /// The passage with the words the recognizer didn't hear underlined in amber.
    static func marked(_ passage: String, missed: [Int]) -> AttributedString {
        let words = passage.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var out = AttributedString()
        for (i, word) in words.enumerated() {
            var piece = AttributedString(word + (i < words.count - 1 ? " " : ""))
            if missed.contains(i) {
                piece.foregroundColor = Color(hex: "#E0A548")
                piece.underlineStyle = .single
            }
            out += piece
        }
        return out
    }
}
