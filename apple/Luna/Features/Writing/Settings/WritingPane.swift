import AppKit
import LunaDesign
import LunaCore
import Charts
import SwiftUI

/// Settings → Writing: the polish card and its shortcut, the talk shortcut,
/// what Luna never reads, the personal dictionary, and the coach.
struct WritingPane: View {
    @Bindable var state: IslandState
    @Environment(WritingHotkeys.self) private var hotkeys
    /// The coach, once launch has made it.
    @Environment(WritingCoach.self) private var writingCoach: WritingCoach?
    var flash: (String) -> Void
    @State private var newWord = ""
    @State private var confirmForget = false
    /// Asked as the pane shows and whenever Luna comes back to the front:
    /// Accessibility is granted in System Settings, another app.
    @State private var trusted = false
    /// The coach's chart, fetched when the pane shows and when the coach
    /// writes (`revision`), never per redraw: it reads every day's record.
    @State private var weeks: [(start: Date, fixes: Int)] = []

    private static let showIn: [ThemedSegment<WritingSettings.ShowIn>] = [
        ThemedSegment(id: .card, label: "Next to the text"), ThemedSegment(id: .notch, label: "In the notch"),
    ]
    private static let looks: [ThemedSegment<WritingSettings.Look>] = [
        ThemedSegment(id: .island, label: "Dark, like the island"), ThemedSegment(id: .glass, label: "Light or dark, glass"),
    ]
    private static let variants: [ThemedSegment<WritingSettings.EnglishVariant>] = [
        ThemedSegment(id: .us, label: "American"), ThemedSegment(id: .uk, label: "British"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            polish
            speak
            privacy
            dictionary
            coach
        }
        .onAppear { trusted = Self.accessibilityTrusted }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = Self.accessibilityTrusted
        }
        .task(id: chartKey) { weeks = state.writing.coachOn ? writingCoach?.weeklyFixes() ?? [] : [] }
    }

    /// What the chart depends on: the coach's writes, and whether it shows.
    private var chartKey: String {
        "\(state.writing.coachOn)/\(writingCoach?.revision ?? -1)"
    }

    // MARK: - Polish

    private var polish: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Polish", symbol: "text.badge.checkmark")
            SettingsCard {
                SettingsToggleRow(title: "Polish with a shortcut", symbol: "keyboard",
                                  subtitle: "Select or copy text in any app, then press it.", isOn: $state.writing.polishOn)
                if state.writing.polishOn {
                    SettingsRow(title: "Shortcut", symbol: "command") {
                        ShortcutRecorderButton(flags: flags(\.polishShortcut), code: code(\.polishShortcut))
                    }
                }
                SettingsRow(title: "Show suggestions", symbol: "rectangle.on.rectangle") {
                    ThemedSegments(segments: Self.showIn, selection: $state.writing.showIn).frame(width: 260)
                }
                SettingsRow(title: "Card", symbol: "paintpalette") {
                    ThemedSegments(segments: Self.looks, selection: $state.writing.look).frame(width: 300)
                }
                .disabled(state.writing.showIn == .notch)
                SettingsRow(title: "English spelling", symbol: "character.book.closed") {
                    ThemedSegments(segments: Self.variants, selection: $state.writing.englishVariant).frame(width: 200)
                }
            }
            SettingsFootnote(text: hotkeys.polish.status == .taken
                ? "⚠️ Another shortcut already uses this combination. Pick a different one."
                : Self.howItReads(trusted: trusted))
            #if !APPSTORE
            if !trusted {
                SettingsAccentButton("Allow Luna to read selections") {
                    AccessibilityBridge.requestTrust()
                    trusted = Self.accessibilityTrusted
                }
            }
            #endif
        }
    }

    nonisolated static func howItReads(trusted: Bool) -> String {
        #if APPSTORE
        "Copy text, then press the shortcut: the card checks what you copied. Or right-click a selection → Services → Polish with Luna. Apple Intelligence does the work, on this Mac."
        #else
        trusted
            ? "The card checks the selection, or what you copied when nothing is selected. Apple Intelligence does the work, on this Mac."
            : "Without Accessibility, the card checks what you copied. Allow it to polish a selection in place."
        #endif
    }

    static var accessibilityTrusted: Bool {
        #if APPSTORE
        false
        #else
        AccessibilityBridge.isTrusted
        #endif
    }

    // MARK: - Speak

    private var speak: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Speak", symbol: "waveform").padding(.top, 10)
            SettingsCard {
                SettingsToggleRow(title: "Hold a shortcut to talk", symbol: "mic",
                                  subtitle: "Let go to get clean text where your cursor is.", isOn: $state.writing.speakOn)
                if state.writing.speakOn {
                    SettingsRow(title: "Shortcut", symbol: "command") {
                        ShortcutRecorderButton(flags: flags(\.speakShortcut), code: code(\.speakShortcut))
                    }
                }
            }
            SettingsFootnote(text: "Apple's speech recognizer listens on this Mac only while you hold the shortcut; nothing is recorded. To rehearse a talk, choose Practice Speaking… in the menu bar.")
        }
    }

    // MARK: - Privacy

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Never read", symbol: "hand.raised").padding(.top, 10)
            SettingsCard {
                ForEach(state.writing.neverRead, id: \.self) { bundleId in
                    SettingsRow(title: Self.appName(bundleId), symbol: "app.badge") {
                        Button { state.writing.neverRead.removeAll { $0 == bundleId } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .help("Let Luna read this app")
                        .accessibilityLabel("Let Luna read \(Self.appName(bundleId))")
                    }
                }
                SettingsRow(title: "Add an app", symbol: "plus.app") {
                    Menu("Running apps") {
                        ForEach(Self.runningApps(excluding: state.writing.neverRead), id: \.id) { app in
                            Button(app.name) { state.writing.neverRead.append(app.id) }
                        }
                    }
                    .fixedSize()
                }
            }
            SettingsFootnote(text: "Luna never reads password fields, and never reads these apps — not even what you copied from them.")
            SettingsCard {
                SettingsToggleRow(title: "Keep short examples for lessons", symbol: "text.quote",
                                  subtitle: "A lesson can quote one sentence of yours. Off, the coach keeps counts only.",
                                  isOn: $state.writing.keepExamples)
                    .onChange(of: state.writing.keepExamples) { _, keep in
                        // Off means off for what was kept too, not only from now on.
                        if !keep { writingCoach?.forgetExamples() }
                    }
                SettingsRow(title: "Writing history", symbol: "trash") {
                    if confirmForget {
                        HStack(spacing: 8) {
                            Button("Cancel") { confirmForget = false }
                            Button("Forget everything", role: .destructive) {
                                writingCoach?.forgetAll()
                                confirmForget = false
                                flash("Writing history forgotten")
                            }
                        }
                    } else {
                        Button("Forget…") { confirmForget = true }
                    }
                }
            }
        }
    }

    // MARK: - Dictionary

    private var dictionary: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Personal dictionary", symbol: "book.closed").padding(.top, 10)
            SettingsCard {
                if !state.writing.dictionary.isEmpty {
                    FlowWords(words: state.writing.dictionary) { word in state.writing.dictionary.removeAll { $0 == word } }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                }
                SettingsRow(title: "Add a word", symbol: "plus") {
                    TextField("Luna, Codex, Divinópolis", text: $newWord)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                        .onSubmit(addWord)
                }
            }
            SettingsFootnote(text: "Names, products and words of your trade that the checker should never flag.")
        }
    }

    private func addWord() {
        let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !state.writing.dictionary.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame })
        else { newWord = ""; return }
        state.writing.dictionary.append(word)
        newWord = ""
    }

    // MARK: - Coach

    private var coach: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Coach", symbol: "graduationcap").padding(.top, 10)
            SettingsCard {
                SettingsToggleRow(title: "Weekly recap and lessons", symbol: "calendar.badge.clock",
                                  subtitle: "Once a week, Home offers what came back most, with a short lesson.",
                                  isOn: $state.writing.coachOn)
                if state.writing.coachOn, writingCoach != nil {
                    WritingInsightsChart(weeks: weeks)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            if !state.writing.mutedRules.isEmpty {
                SettingsFootnote(text: "Not counted, because you know them: " + state.writing.mutedRules.joined(separator: ", ") + ".")
                Button("Count them again") { state.writing.mutedRules = [] }.buttonStyle(.link)
            }
        }
    }

    // MARK: - Helpers

    private func flags(_ path: WritableKeyPath<WritingSettings, KeyboardShortcut>) -> Binding<UInt> {
        Binding(get: { state.writing[keyPath: path].modifiers.rawValue },
                set: { state.writing[keyPath: path].modifiers = NSEvent.ModifierFlags(rawValue: $0) })
    }

    private func code(_ path: WritableKeyPath<WritingSettings, KeyboardShortcut>) -> Binding<UInt16> {
        Binding(get: { state.writing[keyPath: path].keyCode }, set: { state.writing[keyPath: path].keyCode = $0 })
    }

    /// The default list's apps by name, installed or not.
    static let knownNames = [
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7",
        "com.bitwarden.desktop": "Bitwarden", "com.apple.Passwords": "Passwords",
        "com.apple.keychainaccess": "Keychain Access", "com.dashlane.dashlanephonefinal": "Dashlane",
        "org.keepassxc.keepassxc": "KeePassXC", "com.hicknhacksoftware.MacPass": "MacPass",
        "me.proton.pass.electron": "Proton Pass", "in.sinew.Enpass-Desktop": "Enpass",
        "com.markmcguill.strongbox.mac": "Strongbox", "com.lastpass.LastPass": "LastPass",
    ]

    static func appName(_ bundleId: String) -> String {
        if let known = knownNames[bundleId] { return known }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return bundleId }
        return FileManager.default.displayName(atPath: url.path(percentEncoded: false)).replacingOccurrences(of: ".app", with: "")
    }

    struct RunningApp: Identifiable { let id: String; let name: String }

    static func runningApps(excluding: [String]) -> [RunningApp] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app in app.bundleIdentifier.map { RunningApp(id: $0, name: app.localizedName ?? $0) } }
            .filter { !excluding.contains($0.id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Fixes taken per week, eight weeks: one series, the buddy's accent.
struct WritingInsightsChart: View {
    let weeks: [(start: Date, fixes: Int)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Fixes taken per week").font(.system(size: 12, weight: .semibold))
            if weeks.allSatisfy({ $0.fixes == 0 }) {
                Text("Nothing yet. Each fix you keep is counted here, by kind, never by text.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                chart
            }
        }
    }

    private var chart: some View {
        VStack {
            Chart(weeks, id: \.start) { week in
                BarMark(x: .value("Week", week.start, unit: .weekOfYear), y: .value("Fixes", week.fixes))
                    .foregroundStyle(ChartPalette.accent)
                    .cornerRadius(3)
            }
            .chartXAxis { AxisMarks(values: .stride(by: .weekOfYear, count: 2)) { AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 120)
        }
    }
}

/// Words as removable chips, wrapping.
private struct FlowWords: View {
    let words: [String]
    let remove: (String) -> Void

    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(words, id: \.self) { word in
                HStack(spacing: 4) {
                    Text(word).font(.system(size: 12))
                    Button { remove(word) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain)
                        .help("Remove \(word)")
                        .accessibilityLabel("Remove \(word)")
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(SettingsTheme.tile))
            }
        }
    }
}
