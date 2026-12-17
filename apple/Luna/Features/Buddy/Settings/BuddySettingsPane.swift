import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// Settings → Buddy: who lives in the island, how it shows a session's
/// state, its colours and its scenes — with a live stage, and states and
/// emotes to try on it.
struct BuddySettingsPane: View {
    @Bindable var state: IslandState
    /// Not observable, so handed in rather than read from the environment.
    var triggers: SceneTriggers = .shared
    var flash: (String) -> Void

    @State private var stageState: BotState = .idle
    @State private var command: PreviewCommand? = nil
    @State private var emote: PreviewCommand.Kind = .emote(.love)
    @State private var trial: Trial = .desktop("peek")

    /// A scene to try from Settings.
    enum Trial: Hashable {
        case desktop(String), island(String), event(SceneEventKind)
    }

    private var settings: BuddySettings { state.buddySettings }
    private var selected: BuddyID { settings.buddy }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            stage
            tryIt

            SettingsSectionHeader(title: "Choose a buddy", symbol: "person.crop.square").padding(.top, 10)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(BuddyID.allCases, id: \.self) { id in tile(id) }
            }

            SettingsSectionHeader(title: "Showing a session's state", symbol: "circle.dashed").padding(.top, 10)
            SettingsCard {
                SettingsRow(title: "State cue", symbol: "dot.circle.and.hand.point.up.left.fill",
                            subtitle: cueSubtitle) {
                    Picker("State cue", selection: $state.buddySettings.stateCue) {
                        ForEach([StateCue.ringPip, .ring, .pip, .glow, .none], id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
                SettingsToggleRow(title: "Tint the body with the state colour", symbol: "drop.halffull",
                                  subtitle: "The original look. The buddy keeps its own colours when off.",
                                  isOn: $state.buddySettings.tintBody)
            }
            SettingsFootnote(text: "The ring follows the buddy's outline — ears, rays, antenna — and moves with the state: it spins while Claude works, pulses when it needs you, and is dashed when paused. The pip adds a symbol, so the state never rests on colour alone.")

            SettingsSectionHeader(title: "Scenes", symbol: "theatermasks").padding(.top, 10)
            SettingsCard {
                SettingsRow(title: "Come out of the notch", symbol: "sparkles", subtitle: frequencySubtitle) {
                    Picker("Scenes", selection: $state.buddySettings.sceneFrequency) {
                        ForEach(SceneFrequency.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    .onChange(of: settings.sceneFrequency) { triggers.schedule() }
                }
                SettingsToggleRow(title: "Bring messages", symbol: "envelope",
                                  subtitle: "A morning hello, a long task done, GitHub waiting and focus breaks come out on a card. Off, they show in the island.",
                                  isOn: $state.buddySettings.eventScenes)
                SettingsRow(title: "Try a scene", symbol: "play.circle") {
                    HStack(spacing: 8) {
                        Picker("Scene", selection: $trial) {
                            Section("On the desktop") {
                                ForEach(SceneLibrary.desktop(for: selected), id: \.id) { Text($0.label).tag(Trial.desktop($0.id)) }
                            }
                            Section("In the island") {
                                ForEach(SceneLibrary.island(for: selected), id: \.id) { Text($0.label).tag(Trial.island($0.id)) }
                            }
                            Section("Messages") {
                                ForEach(SceneEventKind.allCases, id: \.self) { Text($0.label).tag(Trial.event($0)) }
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                        Button("Play") { playTrial() }
                    }
                }
            }
            SettingsFootnote(text: "Scenes are short, a few seconds each. Nothing comes out during a focus session, over an approval or a question, or while you share your screen; over a full-screen app or while you type, a scene plays inside the island. Click the buddy and it reacts, drag it somewhere else, or shoo it home with its ×. Scenes see where windows are, never what is in them.")

            SettingsSectionHeader(title: "\(selected.displayName)'s colours", symbol: "paintpalette").padding(.top, 10)
            SettingsCard {
                ForEach(Buddies.palette(selected), id: \.key) { entry in
                    SettingsRow(title: entry.label) {
                        ColorPicker(entry.label, selection: colorBinding(entry), supportsOpacity: false).labelsHidden()
                    }
                }
                SettingsRow(title: "Theme", symbol: "circle.lefthalf.filled", subtitle: BuddyTheme.caption(for: selected, overrides: settings.palettes[selected] ?? [:])) {
                    let theme = BuddyTheme.of(selected, overrides: settings.palettes[selected] ?? [:])
                    HStack(spacing: 4) {
                        ForEach([theme.light.accent, theme.dark.accent], id: \.self) { hex in
                            Circle().fill(Color(hex: hex)).frame(width: 16, height: 16)
                                .overlay(Circle().strokeBorder(SettingsTheme.cardStroke))
                        }
                    }
                    .accessibilityHidden(true)
                }
                SettingsRow(title: "Reset to \(selected.displayName)'s own colours", symbol: "arrow.counterclockwise") {
                    Button("Reset") {
                        state.buddySettings.resetColors(of: selected)
                        flash("\(selected.displayName)'s colours reset.")
                    }
                    .disabled(settings.palettes[selected]?.isEmpty ?? true)
                }
            }
        }
    }

    // MARK: Stage

    /// Only the buddy and who it is.
    private var stage: some View {
        HStack(spacing: 18) {
            BuddyPreviewView(buddy: selected, state: stageState, cue: settings.stateCue, tintBody: settings.tintBody,
                                 overrides: settings.palettes[selected] ?? [:], command: command)
                .frame(width: 150, height: 150)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(selected.displayName) · \(selected.kind)").font(.system(size: 17, weight: .semibold))
                Text(selected.blurb).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.04, green: 0.045, blue: 0.06), in: .rect(cornerRadius: 18, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    /// States and emotes to try on the stage above.
    private var tryIt: some View {
        let signature = Buddies.signatureEmotes(selected)
        return SettingsCard {
            SettingsRow(title: "State", symbol: "circle.lefthalf.filled",
                        subtitle: "How \(selected.displayName) looks while a session is in this state.") {
                Picker("State", selection: $stageState) {
                    ForEach(BotState.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(width: 140)
            }
            SettingsRow(title: "Emote", symbol: "face.smiling",
                        subtitle: "Shared by all, played its own way — ★ are \(selected.displayName)'s own.") {
                HStack(spacing: 8) {
                    Picker("Emote", selection: $emote) {
                        Section("Every buddy") {
                            ForEach(BotEmote.everyBuddy, id: \.self) { Text(sentence($0.label)).tag(PreviewCommand.Kind.emote($0)) }
                            Text("Wave").tag(PreviewCommand.Kind.wave)
                        }
                        Section("\(selected.displayName)'s own") {
                            ForEach(signature, id: \.self) { Text("★ " + sentence($0.label)).tag(PreviewCommand.Kind.emote($0)) }
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    Button("Play") { command = PreviewCommand(kind: emote) }
                }
                .fixedSize()
            }
        }
    }

    // MARK: Grid

    private func tile(_ id: BuddyID) -> some View {
        SettingsSelectionCard(isSelected: id == selected, action: {
            state.buddySettings.buddy = id
            stageState = .idle
            emote = .emote(.love)
        }) {
            VStack(spacing: 2) {
                BuddyPreviewView(buddy: id, overrides: settings.palettes[id] ?? [:])
                    .frame(width: 70, height: 70)
                    .allowsHitTesting(false)
                Text(id.displayName).font(.system(size: 12, weight: .medium))
                Text(id.kind).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
        .accessibilityLabel("\(id.displayName), \(id.kind)")
    }

    private func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    // MARK: Scenes

    private var frequencySubtitle: String {
        switch settings.sceneFrequency {
        case .off: "Never on its own. Messages and Try still play."
        case .nowAndThen: "Every 20 to 40 minutes while you are around."
        case .often: "Every 5 to 10 minutes while you are around."
        }
    }

    private func playTrial() {
        let why: String?
        switch trial {
        case .desktop(let id):
            guard let s = SceneLibrary.desktop(for: selected).first(where: { $0.id == id }) else { return }
            why = triggers.tryScene(s)
        case .island(let id):
            guard let s = SceneLibrary.island(for: selected).first(where: { $0.id == id }) else { return }
            why = triggers.tryScene(SceneLibrary.visit(s), inIsland: true)
        case .event(let kind):
            why = triggers.tryScene(SceneLibrary.event(kind.sample))
        }
        if let why { flash(why) }
    }

    // MARK: Helpers

    private var cueSubtitle: String {
        switch settings.stateCue {
        case .ringPip: "A ring around the buddy, and a pip with a symbol."
        case .ring:    "A ring around the buddy that moves with the state."
        case .pip:     "A dot with a symbol at the buddy's side."
        case .glow:    "A soft glow behind the buddy, and the original badge."
        case .none:    "Only the buddy's face and motion."
        }
    }

    private func colorBinding(_ entry: PaletteEntry) -> Binding<Color> {
        Binding(
            get: { Color(hex: settings.color(for: entry.key, of: selected) ?? entry.hex) },
            set: { state.buddySettings.setColor($0.hexString, for: entry.key, of: selected) }
        )
    }
}

extension BuddyID {
    /// One line about the buddy, for Settings.
    var blurb: String {
        switch self {
        case .luna:   "The moon, with real maria and craters on a turning sphere."
        case .chip:  "A head-only robot with an antenna and LED eyes."
        case .wisp:   "A ghost. It floats, and its hem never stops moving."
        case .miso:   "A cat whose ears flick to wave and go flat when something is wrong."
        case .sol:    "The sun. Its rays turn faster while a session is working."
        case .hoot:   "An owl with big eyes in pale discs; a wing lifts to wave."
        case .ember:  "A flame: the whole body takes the state colour."
        case .sprout: "A cactus that flowers when a task finishes."
        case .pixel:  "A small CRT with a prompt and phosphor eyes."
        case .kai:    "A guy in a big wig and round glasses. The wig slips when things go wrong."
        case .memo:   "A paperclip assistant that bends its wire to say things."
        case .bruk:   "An orc in a horned helmet. Smashes files flat, and flexes when a session finishes."
        }
    }
}

extension BotState {
    var label: String {
        switch self {
        case .idle: "Idle"
        case .working: "Working"
        case .thinking: "Thinking"
        case .searching: "Searching"
        case .approval: "Approval"
        case .question: "Question"
        case .error: "Error"
        case .finished: "Finished"
        case .ratelimit: "Rate limit"
        case .sleeping: "Sleeping"
        case .dizzy: "Dazed"
        }
    }
}

extension Color {
    /// `#RRGGBB` in sRGB.
    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return RGB(c.redComponent, c.greenComponent, c.blueComponent).hex
    }
}

