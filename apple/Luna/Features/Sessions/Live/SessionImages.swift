import Foundation
import AppKit
import UniformTypeIdentifiers
import Vision

/// Images a session's message carries (docs/notch/SESSION-ROADMAP.md §4.13), each
/// engine its own way: Claude Code as base64 content blocks, Codex as
/// `localImage` paths, Apple's runner (which takes no image on macOS 26) as
/// what Vision reads in it on this Mac. A pasted image is saved under Luna's
/// own Application Support folder, never in the project, and goes when the
/// user clears it.
enum SessionImages {
    /// The Messages API's limit for one image.
    nonisolated static let largest = 5 << 20

    nonisolated static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image)
    }

    nonisolated static func mediaType(_ url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        default: nil
        }
    }

    /// Claude's block for one image, or nil when it can't go (a kind the API refuses, too big, unreadable).
    nonisolated static func claudeBlock(_ url: URL) -> [String: Any]? {
        guard let type = mediaType(url), let data = try? Data(contentsOf: url), data.count <= largest else { return nil }
        return ["type": "image", "source": ["type": "base64", "media_type": type, "data": data.base64EncodedString()]]
    }

    /// For an agent that can't take the image itself mid-turn: where it is.
    nonisolated static func footer(_ images: [URL]) -> String {
        images.isEmpty ? "" : "\n\nImages attached (open them as needed):\n" + images.map { "- \($0.path)" }.joined(separator: "\n")
    }

    /// What Vision reads in an image on this Mac: its text and what it shows. Never in the test host.
    static func described(_ url: URL) async -> String {
        let name = url.lastPathComponent
        guard !HookServer.isTestHost else { return "[Image \(name)]" }
        var parts: [String] = []
        if let text = try? await RecognizeTextRequest().perform(on: url) {
            let lines = text.compactMap { $0.topCandidates(1).first?.string }
            if !lines.isEmpty { parts.append("its text reads: \"" + lines.joined(separator: " ").prefix(1500) + "\"") }
        }
        if let labels = try? await ClassifyImageRequest().perform(on: url) {
            let top = labels.filter { $0.confidence > 0.3 }.prefix(5).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
            if !top.isEmpty { parts.append("it shows: " + top.joined(separator: ", ")) }
        }
        return Self.describedLine(name: name, parts: parts)
    }

    nonisolated static func describedLine(name: String, parts: [String]) -> String {
        "[Image \(name), read on this Mac (Apple's model sees no images): " + (parts.isEmpty ? "nothing could be read in it" : parts.joined(separator: "; ")) + ".]"
    }

    /// An image on the pasteboard saved as a PNG under Application Support/Luna/attachments, or nil.
    static func savePasted(_ pasteboard: NSPasteboard = .general) -> URL? {
        guard !HookServer.isTestHost, let image = NSImage(pasteboard: pasteboard),
              let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let folder = support.appendingPathComponent("Luna/attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Pasted \(Self.stamp()).png")
        return (try? png.write(to: url)) == nil ? nil : url
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f.string(from: Date())
    }
}
