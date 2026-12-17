import SwiftUI
import LunaDesign
import AppKit

/// An app as Settings lists it: its bundle ID and its name.
struct AppChoice: Identifiable, Equatable, Sendable {
    /// The bundle ID: what a setting keeps.
    let id: String
    let name: String

    /// The regular apps running now — Luna among them; `AppTokens.offered`
    /// leaves it out.
    @MainActor
    static func running() -> [AppChoice] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in app.bundleIdentifier.map { AppChoice(id: $0, name: app.localizedName ?? $0) } }
    }

    /// What an app is called: running, its own name; installed, its bundle's;
    /// neither, its bundle ID.
    @MainActor
    static func name(of bundleId: String) -> String {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first,
           let name = app.localizedName { return name }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return bundleId }
        return FileManager.default.displayName(atPath: url.path(percentEncoded: false)).replacingOccurrences(of: ".app", with: "")
    }

    /// Where apps are installed: for everyone, macOS's own, and the user's.
    nonisolated static let applicationFolders: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/System/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
    ]

    /// The apps installed in `folders` and one folder down (Terminal is in
    /// Utilities), each once, in the order found. `contents` lists a folder
    /// and `bundle` reads an app's ID and name; both are handed in so a test
    /// reads no disk. Slow enough on a full /Applications to be read once,
    /// off the main thread, when a list needs it.
    nonisolated static func installed(in folders: [URL] = applicationFolders,
                                      contents: (URL) -> [URL] = AppChoice.folderContents,
                                      bundle: (URL) -> AppChoice? = AppChoice.bundle(at:)) -> [AppChoice] {
        var found: [AppChoice] = [], seen = Set<String>()
        func look(in folder: URL, depth: Int) {
            for item in contents(folder) {
                if item.pathExtension == "app" {
                    if let app = bundle(item), seen.insert(app.id).inserted { found.append(app) }
                } else if depth == 0 {
                    look(in: item, depth: 1)
                }
            }
        }
        for folder in folders { look(in: folder, depth: 0) }
        return found
    }

    /// A folder's items, hidden ones left out; none for a file or a folder
    /// that is not there.
    nonisolated static func folderContents(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    /// An app bundle's ID and the name Finder shows; nil for one without an ID.
    nonisolated static func bundle(at url: URL) -> AppChoice? {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        let name = FileManager.default.displayName(atPath: url.path(percentEncoded: false))
        return AppChoice(id: id, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
    }

    /// The app's own icon, as Finder shows it; nil when it is not installed.
    @MainActor
    static func icon(of bundleId: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
    }
}

/// Apps as tokens: each chosen app's icon and name with a button that takes
/// it off, then Add, a menu of the regular apps running now. A list of
/// bundle IDs is all it keeps. Settings → Focus's "Hide while focusing";
/// any setting that is a list of apps can use it.
struct AppTokens: View {
    @Binding var bundleIds: [String]
    /// The apps Add offers, before `offered` sorts them: the ones running
    /// now, or a snapshot's own.
    var running: @MainActor () -> [AppChoice] = { AppChoice.running() }
    var own: String? = Bundle.main.bundleIdentifier

    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(bundleIds, id: \.self) { token($0) }
            add
        }
    }

    private func token(_ bundleId: String) -> some View {
        let name = AppChoice.name(of: bundleId)
        return HStack(spacing: 5) {
            Group {
                if let icon = AppChoice.icon(of: bundleId) {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary)
                }
            }
            .frame(width: 16, height: 16)
            Text(name).font(.system(size: 12)).lineLimit(1)
            Button { bundleIds.removeAll { $0 == bundleId } } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove \(name)")
            .accessibilityLabel("Remove \(name)")
        }
        .padding(.leading, 4).padding(.trailing, 8).padding(.vertical, 3)
        .background(Capsule().fill(SettingsTheme.tile))
    }

    private var add: some View {
        let offered = Self.offered(running: running(), chosen: bundleIds, own: own)
        return Menu {
            ForEach(offered) { app in
                Button(app.name) { bundleIds.append(app.id) }
            }
        } label: {
            // The one action here: the buddy's accent, as the mockup has it.
            Label("Add", systemImage: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SettingsTheme.accent)
                .padding(.vertical, 3)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(offered.isEmpty)
    }

    /// What Add offers: the running apps by name, each once, without Luna
    /// and without the ones chosen already.
    nonisolated static func offered(running: [AppChoice], chosen: [String], own: String?) -> [AppChoice] {
        var seen = Set(chosen)
        if let own { seen.insert(own) }
        return running
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
