import SwiftUI
import LunaDesign
import LunaMachine

/// Settings → Harness → Storage: what the Harness's Docker holds, when it cleans it, and a cleanup now.
/// A cleanup is always a dry run first: its list shows, and only Remove on that list starts the real run.
struct StoragePane: View {
    let desk: DockerDesk
    let settings: SettingsAreaDesk

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MachinePaneLead(text: "What the Harness's Docker holds, and when the Harness removes what it no longer uses: old runner images, build cache and its own leftovers.")
            if desk.isOlderMachine {
                MachineAwayStrip(off: "Storage isn't on this Harness", detail: DockerDesk.olderMachine)
            } else {
                usage
                schedule
                cleanup
            }
        }
        .task {
            await desk.load()
            if !settings.isRead { await settings.load() }
        }
    }

    // MARK: Usage

    @ViewBuilder private var usage: some View {
        HStack {
            SettingsSectionHeader(title: "Docker now", symbol: "internaldrive")
            Spacer()
            Button(desk.isLoading ? "Reading…" : "Refresh") { Task { await desk.load() } }
                .buttonStyle(InspectorButtonStyle(tone: .plain, height: 20, size: 11, ink: SettingsTheme.accent)).fixedSize()
                .disabled(desk.isLoading)
        }
        if let problem = desk.problem { MachineAwayStrip(off: "Docker's usage can't be read", detail: problem) }
        SettingsCard {
            if let u = desk.usage {
                SettingsRow(title: "In total", subtitle: Self.reclaimable(u)) {
                    Text(DockerUsage.size(u.totalBytes)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                }
                ForEach(u.kinds) { k in KindRow(usage: k) }
            } else {
                Text(desk.isLoading ? "Reading…" : "Not read yet.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
    }

    /// "30 GB can be freed".
    nonisolated static func reclaimable(_ u: DockerUsage) -> String {
        let free = u.kinds.reduce(0) { $0 + $1.reclaimableBytes }
        return free > 0 ? "\(DockerUsage.size(free)) is not in use" : "All of it is in use"
    }

    // MARK: Schedule

    @ViewBuilder private var schedule: some View {
        let values = DockerValues(values: settings.shown)
        SettingsSectionHeader(title: "Cleanup", symbol: "calendar.badge.clock").padding(.top, 6)
        SettingsCard {
            SettingsRow(title: "Schedule", symbol: "clock", subtitle: "Runs only when no ticket runs. Off, only Clean up now removes anything.") {
                MachineChoice(label: "Schedule", value: values.schedule, choices: DockerValues.Schedule.allCases.filter { $0 != .unknown }.map { ($0.title, $0) }) { pick in
                    guard let pick else { return }
                    settings.edit { v in var d = DockerValues(values: v); d.schedule = pick; v = d.values }
                }
            }
            SettingsRow(title: "Disk limit", symbol: "gauge.with.dots.needle.67percent", subtitle: "Above this much Docker data, a cleanup runs before its time.") {
                MachineNumberField(label: "Disk limit", value: Double(values.diskLimitGb), unit: "GB", width: 64) { n in
                    guard let n, n >= 1 else { return }
                    settings.edit { v in var d = DockerValues(values: v); d.diskLimitGb = Int(n); v = d.values }
                }
            }
            SettingsRow(title: "Build cache to keep", symbol: "shippingbox", subtitle: "Kept so that the next image build stays fast.") {
                MachineNumberField(label: "Build cache to keep", value: Double(values.keepBuildCacheGb), unit: "GB", width: 64) { n in
                    guard let n else { return }
                    settings.edit { v in var d = DockerValues(values: v); d.keepBuildCacheGb = Int(n); v = d.values }
                }
            }
            SettingsToggleRow(title: "Also clean other unused Docker data", symbol: "exclamationmark.triangle",
                              subtitle: "This can remove volumes and images of other projects on this Docker.",
                              isOn: Binding(get: { values.includeOther }, set: { on in
                                  settings.edit { v in var d = DockerValues(values: v); d.includeOther = on; v = d.values }
                              }))
        }
        .disabled(!settings.isRead || settings.isSaving)
        MachineSaveBar(isDirty: settings.isDirty, isSaving: settings.isSaving, notice: settings.notice, problem: settings.problem,
                       discard: { settings.discard() }, save: { Task { await settings.save() } })
    }

    // MARK: Clean up now

    @ViewBuilder private var cleanup: some View {
        SettingsSectionHeader(title: "Clean up now", symbol: "trash").padding(.top, 6)
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                phase
                if let last = desk.usage?.lastRun { LastRunLine(run: last) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    @ViewBuilder private var phase: some View {
        switch desk.phase {
        case .idle:
            HStack {
                Text("First Luna shows what a cleanup would remove. Nothing is removed until you confirm.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Show what goes") { Task { await desk.preview() } }
                    .buttonStyle(InspectorButtonStyle(tone: .primary)).fixedSize()
                    .disabled(desk.usage?.running == true)
            }
        case .previewing:
            busy("Finding what a cleanup would remove…")
        case .preview(let result):
            if result.items.isEmpty {
                HStack {
                    Text("Nothing to remove now.").font(.system(size: 12))
                    Spacer()
                    Button("OK") { desk.dismiss() }.buttonStyle(InspectorButtonStyle(tone: .grey))
                }
            } else {
                ItemList(items: result.items)
                HStack {
                    Text("\(result.items.count) items, \(DockerUsage.size(result.freedBytes))").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    Spacer()
                    Button("Cancel") { desk.dismiss() }.buttonStyle(InspectorButtonStyle(tone: .grey))
                    Button("Remove \(DockerUsage.size(result.freedBytes))") { Task { await desk.confirm() } }
                        .buttonStyle(InspectorButtonStyle(tone: .primary)).fixedSize()
                        .disabled(!desk.canConfirm)
                }
            }
        case .cleaning:
            busy("Removing…")
        case .done(let result):
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(InspectorInk.added).accessibilityHidden(true)
                Text(Self.doneLine(result)).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("OK") { desk.dismiss() }.buttonStyle(InspectorButtonStyle(tone: .grey))
            }
        case .failed(let why):
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(InspectorInk.removed).accessibilityHidden(true)
                Text(why).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer()
                Button("OK") { desk.dismiss() }.buttonStyle(InspectorButtonStyle(tone: .grey))
            }
        }
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    /// "Freed 6 GB. Docker refused 1 item."
    nonisolated static func doneLine(_ r: DockerCleanupResult) -> String {
        let freed = "Freed \(DockerUsage.size(r.freedBytes))."
        guard !r.failed.isEmpty else { return freed }
        return freed + " Docker refused \(r.failed.count) \(r.failed.count == 1 ? "item" : "items"): \(r.failed.map(\.name).joined(separator: ", "))."
    }
}

/// One kind's size, what no container uses, and the Harness's part.
private struct KindRow: View {
    let usage: DockerUsage.KindUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(usage.kind.title).font(.system(size: 12.5))
                Spacer()
                Text(DockerUsage.size(usage.totalBytes)).font(.system(size: 12)).monospacedDigit()
            }
            GeometryReader { g in
                let total = max(usage.totalBytes, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    Capsule().fill(SettingsTheme.accent.opacity(0.85)).frame(width: g.size.width * min(1, (usage.totalBytes - usage.reclaimableBytes) / total))
                }
            }
            .frame(height: 5)
            .accessibilityHidden(true)
            Text(StorageWords.detail(usage)).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// What a dry run would remove, one line an item.
private struct ItemList: View {
    let items: [DockerCleanupResult.Item]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    HStack(spacing: 8) {
                        Text(item.kind.title).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 76, alignment: .leading)
                        Text(item.name).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer(minLength: 8)
                        Text(DockerUsage.size(item.bytes)).font(.system(size: 11.5)).monospacedDigit()
                    }
                }
            }
        }
        .frame(maxHeight: 180)
    }
}

/// The last cleanup that ended: when, why, how much.
private struct LastRunLine: View {
    let run: DockerCleanupRun

    var body: some View {
        Text(StorageWords.lastRun(run, now: .now)).font(.system(size: 11)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

/// The pane's words, pure.
enum StorageWords {
    /// "18 GB not in use · 1 GB is the Harness's".
    static func detail(_ u: DockerUsage.KindUsage) -> String {
        var parts = [u.reclaimableBytes > 0 ? "\(DockerUsage.size(u.reclaimableBytes)) not in use" : "All in use"]
        if let mine = u.machineBytes { parts.append("\(DockerUsage.size(mine)) is the Harness's") }
        return parts.joined(separator: " · ")
    }

    /// "Last cleanup 2 hours ago, on the schedule: freed 5 GB." / "Last cleanup failed 2 hours ago: why."
    static func lastRun(_ run: DockerCleanupRun, now: Date) -> String {
        let when = (run.finishedAt ?? run.createdAt).flatMap(date).map { RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: now) }
        let at = when.map { " \($0)" } ?? ""
        guard let r = run.result, run.state == .done else {
            return "Last cleanup failed\(at)" + (run.error.map { ": \($0)" } ?? ".")
        }
        let why = switch r.trigger {
        case .schedule: ", on the schedule"
        case .disk: ", because Docker was over its limit"
        case .person: ", started by you"
        case .unknown: ""
        }
        let failed = r.failed.isEmpty ? "" : " Docker refused \(r.failed.count)."
        return "Last cleanup\(at)\(why): freed \(DockerUsage.size(r.freedBytes)).\(failed)"
    }

    private static func date(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }
}
