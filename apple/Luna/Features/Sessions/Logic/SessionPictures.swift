import Foundation
import UniformTypeIdentifiers

/// The session's pictures, pure (GxComposer.dc.html, pin 9): the images its prompts carried and the
/// ones the agent read (a Read row whose path is an image, drawn from the file on disk: the stream
/// carries the path, not the picture), in thread order, for Luna's own viewer and its ‹ ›; and what a
/// drop on the window's composer becomes.
enum SessionPictures {
    struct Picture: Equatable, Identifiable, Sendable {
        let url: URL
        /// The agent read it (a Read row), rather than you attaching it.
        let read: Bool
        var id: String { url.path }
    }

    /// What one dropped item becomes: a folder's path pill, a thumbnail, or a file's pill.
    enum Dropped: Equatable, Sendable { case folder, image, file }

    nonisolated static let maxZoom: Double = 8

    nonisolated static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image)
    }

    /// A Read row's picture: its path, when that is an image.
    nonisolated static func readImage(_ tool: ToolRecord?) -> URL? {
        guard let tool, tool.kind == .read, !tool.detail.isEmpty else { return nil }
        let url = URL(fileURLWithPath: tool.detail)
        return isImage(url) ? url : nil
    }

    /// Every picture once, in thread order: each prompt's images, each Read row's image.
    nonisolated static func all(_ messages: [AgentMessage]) -> [Picture] {
        var seen = Set<String>(), out: [Picture] = []
        func add(_ url: URL, read: Bool) {
            guard seen.insert(url.path).inserted else { return }
            out.append(Picture(url: url, read: read))
        }
        for m in messages {
            if m.role == .user { m.images.forEach { add($0, read: false) } }
            if let url = readImage(m.tool) { add(url, read: true) }
        }
        return out
    }

    nonisolated static func index(of url: URL, in pictures: [Picture]) -> Int? {
        pictures.firstIndex { $0.url.path == url.path }
    }

    /// ‹ › round the ends.
    nonisolated static func step(_ i: Int, count: Int, forward: Bool) -> Int {
        guard count > 0 else { return 0 }
        return ((i + (forward ? 1 : -1)) % count + count) % count
    }

    /// "3 / 6".
    nonisolated static func counter(_ i: Int, count: Int) -> String { "\(i + 1) / \(count)" }

    /// The viewer's zoom after a pinch or a button: never under the fit, never past `maxZoom`.
    nonisolated static func zoomed(_ scale: Double, by factor: Double) -> Double {
        min(maxZoom, max(1, scale * factor))
    }

    nonisolated static func dropped(_ url: URL, isFolder: Bool) -> Dropped {
        if isFolder { return .folder }
        return isImage(url) ? .image : .file
    }

    /// Over the composer while files are dragged onto it.
    nonisolated static func dropCaption(_ count: Int) -> String {
        guard count > 0 else { return "Drop to attach" }
        return "Drop to attach \(count) file\(count == 1 ? "" : "s")"
    }

    /// A folder's pill: its path, from home as ~.
    nonisolated static func folderLabel(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
