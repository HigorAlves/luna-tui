import AppKit
import LunaMachine

/// A ticket's evidence files, read with Luna's own token into a private
/// temporary folder and opened from there, never by a link that would carry
/// the token. They go as their ticket closes, and all of them at launch.
@MainActor
struct TicketArtifacts {
    static let shared = TicketArtifacts(root: FileManager.default.temporaryDirectory.appending(path: HookServer.isTestHost ? "luna-evidence-tests" : "luna-evidence"))

    let root: URL

    func open(_ artifact: TicketArtifact, of workspace: TicketWorkspace, refuse: (String) -> Void, show: (URL) -> Void = { NSWorkspace.shared.open($0) }) async {
        let id = MachineBoardMap.wire(workspace.id), name = Self.fileName(artifact)
        // Only what is looked at opens: a file that runs never does.
        guard Self.opens(name) else { return refuse("Luna doesn't open this kind of file. It is in the Harness's evidence.") }
        do {
            guard let data = try await workspace.source.ask({ try await $0.artifact(ticket: id, artifact.id) }), !workspace.isClosed else { return }
            let folder = folder(workspace.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = folder.appending(path: name)
            try data.write(to: file, options: .atomic)
            show(file)
        } catch { refuse(MachineBacking.words(error)) }
    }

    /// The ticket closed: what was opened from it goes.
    func clear(ticket: UUID) { remove(folder(ticket)) }

    /// At launch: whatever an earlier one left.
    func clear() { remove(root) }

    private func folder(_ ticket: UUID) -> URL { root.appending(path: MachineBoardMap.wire(ticket)) }
    private func remove(_ url: URL) { if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) } }

    /// Its name on this Mac, the machine's words kept to one plain file name.
    nonisolated static func fileName(_ artifact: TicketArtifact) -> String {
        let name = artifact.name ?? (artifact.isImage ? "evidence.png" : "evidence.bin")
        let last = name.split(separator: "/").last.map(String.init) ?? "evidence"
        return "\(artifact.id)-\(last)".map { $0.isLetter || $0.isNumber || "-_. ".contains($0) ? $0 : "-" }.reduce(into: "") { $0.append($1) }
    }

    nonisolated static func opens(_ name: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "mp4", "webm", "mov", "txt", "log", "md", "json", "har", "csv", "vtt"].contains((name as NSString).pathExtension.lowercased())
    }
}
