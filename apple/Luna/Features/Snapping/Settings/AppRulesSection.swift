import SwiftUI
import LunaDesign
import AppKit

/// Settings → Snapping → Behaviour, App rules: where an app's new windows
/// go. Each rule is an app, a size from the palette, when (every new window
/// or the first) and a display. Luna places the window once, as it opens
/// (`AppRulesController`), and leaves it alone after.
struct AppRulesSection: View {
    @Binding var rules: [AppRule]
    /// The palette's cards: what a rule's size is picked from.
    let cards: [PaletteCard]
    /// Each display's name now, for a rule's Display.
    let displayNames: [String]
    /// The apps Add offers first: the ones running now, or a snapshot's own.
    var running: @MainActor () -> [AppChoice] = { AppChoice.running() }
    /// Then the installed ones, read once off the main thread.
    var installed: @Sendable () async -> [AppChoice] = { await Task.detached { AppChoice.installed() }.value }
    var own: String? = Bundle.main.bundleIdentifier
    @State private var installedApps: [AppChoice] = []

    /// A size a rule can pick, by the name the palette has for it.
    struct Size: Equatable, Hashable, Identifiable, Sendable {
        var name: String
        var target: AppRule.Target
        var id: AppRule.Target { target }
    }

    /// Every zone on the palette, card by card, each frame once: the sizes
    /// the shortcuts name first, then your layouts' zones by the layout's
    /// name and a letter, as the Layouts editor marks them. A rule's own
    /// size that the palette no longer shows stays listed while it is
    /// chosen, so the menu never shows nothing.
    nonisolated static func sizes(cards: [PaletteCard], keeping target: AppRule.Target? = nil) -> [Size] {
        var sizes: [Size] = [], frames = Set<GridFrame>()
        for card in cards {
            for zone in card.zones {
                guard let id = zone.id, let name = label(id), frames.insert(zone.frame).inserted else { continue }
                sizes.append(Size(name: name, target: .init(frame: zone.frame, command: id)))
            }
        }
        for card in cards {
            for (i, zone) in card.zones.enumerated() where zone.id == nil {
                guard frames.insert(zone.frame).inserted else { continue }
                sizes.append(Size(name: "\(card.name) \(LayoutLetters.letter(i))", target: .init(frame: zone.frame, command: nil)))
            }
        }
        if let target, !frames.contains(target.frame) {
            sizes.append(Size(name: target.command.flatMap(label) ?? "Custom size", target: target))
        }
        return sizes
    }

    private nonisolated static func label(_ id: SnapCommand.ID) -> String? {
        SnapCommand.defaults.first { $0.id == id }?.label
    }

    /// The window's own display, then each one connected, then the one a
    /// rule names if it is not connected now: a rule is kept for when it is.
    nonisolated static func displays(connected: [String], keeping current: AppRule.Display) -> [AppRule.Display] {
        var list: [AppRule.Display] = [.windowsOwn]
        for name in connected where !list.contains(.named(name)) { list.append(.named(name)) }
        if !list.contains(current) { list.append(current) }
        return list
    }

    nonisolated static func displayName(_ display: AppRule.Display, connected: [String]) -> String {
        switch display {
        case .windowsOwn: "The window's own"
        // The built-in screen by the name the palette's chips give it: the
        // full one does not fit beside the size and When.
        case .named(let name):
            connected.contains(name) ? SnapIslandView.chipName(name) : "\(SnapIslandView.chipName(name)) (not connected)"
        }
    }

    nonisolated static func whenName(_ when: AppRule.When) -> String {
        switch when {
        case .everyNewWindow: "Every new window"
        case .firstWindow:    "First window"
        }
    }

    /// What Add offers: the apps running now, then the installed ones not
    /// among them, each by name, without Luna and without an app that has a
    /// rule already — a second rule would only hide the first.
    nonisolated static func addable(running: [AppChoice], installed: [AppChoice], ruled: [String],
                                    own: String?) -> (running: [AppChoice], installed: [AppChoice]) {
        let live = AppTokens.offered(running: running, chosen: ruled, own: own)
        let rest = AppTokens.offered(running: installed, chosen: ruled + live.map(\.id), own: own)
        return (live, rest)
    }

    /// A new rule for `app`: on `size`, for every new window, on the
    /// window's own display — the choice that surprises least, changed in
    /// its row. With no size to offer, the whole screen.
    nonisolated static func rule(for app: AppChoice, size: Size?) -> AppRule {
        let screen = AppRule.Target(frame: .init(col: 0, row: 0, cols: 24, rows: 12), command: .maximize)
        return AppRule(bundleId: app.id, appName: app.name, target: size?.target ?? screen,
                       display: .windowsOwn, when: .everyNewWindow)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "App rules", symbol: "macwindow.badge.plus")
                .padding(.top, 14)
            SettingsCard {
                ForEach(rules) { ruleRow($0) }
                addRow
            }
            SettingsFootnote(text: "Luna places a ruled app's window once, as it opens. Move it yourself and Luna leaves it alone.")
        }
        .task {
            guard installedApps.isEmpty else { return }
            installedApps = await installed()
        }
    }

    // MARK: - A rule

    private func ruleRow(_ rule: AppRule) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                appIcon(rule.bundleId)
                Text(rule.appName).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 8)
                Button { rules.removeAll { $0.id == rule.id } } label: {
                    Image(systemName: "trash").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Delete this rule")
                .accessibilityLabel("Delete the rule for \(rule.appName)")
            }
            HStack(alignment: .bottom, spacing: 10) {
                field("Size") {
                    HStack(spacing: 6) {
                        TargetThumbnail(frame: rule.target.frame)
                        Picker("Size", selection: size(of: rule)) {
                            ForEach(Self.sizes(cards: cards, keeping: rule.target)) { Text($0.name).tag($0.target) }
                        }
                        .labelsHidden()
                    }
                }
                field("When") {
                    Picker("When", selection: value(rule, \.when)) {
                        ForEach(AppRule.When.allCases, id: \.self) { Text(Self.whenName($0)).tag($0) }
                    }
                    .labelsHidden()
                }
                field("Display") {
                    Picker("Display", selection: value(rule, \.display)) {
                        ForEach(Self.displays(connected: displayNames, keeping: rule.display), id: \.self) {
                            Text(Self.displayName($0, connected: displayNames)).tag($0)
                        }
                    }
                    .labelsHidden()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func field(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10.5)).foregroundStyle(.secondary)
            control()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func appIcon(_ bundleId: String) -> some View {
        Group {
            if let icon = AppChoice.icon(of: bundleId) {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    /// The rule's size as the menu lists it: the palette's size of the same
    /// frame, whichever card it came from.
    private func size(of rule: AppRule) -> Binding<AppRule.Target> {
        Binding(get: {
            let current = rules.first { $0.id == rule.id }?.target ?? rule.target
            return Self.sizes(cards: cards, keeping: current).first { $0.target.frame == current.frame }?.target ?? current
        }, set: { target in
            update(rule) { $0.target = target }
        })
    }

    private func value<Value>(_ rule: AppRule, _ keyPath: WritableKeyPath<AppRule, Value>) -> Binding<Value> {
        Binding(get: { (rules.first { $0.id == rule.id } ?? rule)[keyPath: keyPath] },
                set: { new in update(rule) { $0[keyPath: keyPath] = new } })
    }

    private func update(_ rule: AppRule, _ change: (inout AppRule) -> Void) {
        guard let i = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        change(&rules[i])
    }

    // MARK: - Add

    private var addRow: some View {
        let offered = Self.addable(running: running(), installed: installedApps, ruled: rules.map(\.bundleId), own: own)
        return HStack {
            Menu {
                Section("Running") {
                    ForEach(offered.running) { app in Button(app.name) { add(app) } }
                }
                if !offered.installed.isEmpty {
                    Section("Installed") {
                        ForEach(offered.installed) { app in Button(app.name) { add(app) } }
                    }
                }
            } label: {
                // The one action here: the buddy's accent, as Hide while focusing has it.
                Label("Add a Rule", systemImage: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SettingsTheme.accent)
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(offered.running.isEmpty && offered.installed.isEmpty)
            Spacer()
            if rules.isEmpty {
                Text("Terminal in the right third, say")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 40)
    }

    private func add(_ app: AppChoice) {
        rules.append(Self.rule(for: app, size: Self.sizes(cards: cards).first))
    }
}

/// The letters a layout's zones go by — A, B, C — in the Layouts editor and
/// wherever a zone is named.
enum LayoutLetters {
    nonisolated static func letter(_ index: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return index < letters.count ? String(letters[index]) : "\(index + 1)"
    }
}
