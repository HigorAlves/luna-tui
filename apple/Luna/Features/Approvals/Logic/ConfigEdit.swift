import Foundation

/// A change to another CLI's file (Codex's `hooks.json`, a skills folder's
/// links' record): what it was when shown, what it becomes, and the lines
/// that change, for the user to see before saying yes. Applied only from that
/// click: never if the file changed since it was shown, always after a dated
/// backup (`<name>.bak-yyyyMMdd-HHmmss` beside it) when there was a file.
/// `original` nil = there was no file; `edited` nil = the file goes.
struct ConfigEdit: Equatable, Identifiable {
    let file: URL
    let original: Data?
    let edited: Data?

    var id: String { "\(file.path)#\(original?.hashValue ?? 0)#\(edited?.hashValue ?? 0)" }

    /// Only the lines that change.
    var changes: [DiffLine] {
        Diff.lines(old: original.map { String(decoding: $0, as: UTF8.self) } ?? "",
                   new: edited.map { String(decoding: $0, as: UTF8.self) } ?? "")
            .filter { $0.mark == .added || $0.mark == .removed }
    }

    enum Problem: LocalizedError, Equatable {
        case changedSinceShown
        var errorDescription: String? {
            switch self {
            case .changedSinceShown: "The file changed since it was shown. Nothing was written; look again."
            }
        }
    }

    static func backupURL(for file: URL, now: Date = Date()) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return file.deletingLastPathComponent().appendingPathComponent("\(file.lastPathComponent).bak-\(f.string(from: now))")
    }

    /// Writes it: the file read again and compared with what was shown, a
    /// dated backup, then the new text (atomically) or the file removed.
    func apply(now: Date = Date()) throws {
        let fm = FileManager.default
        let current = fm.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        guard current == original else { throw Problem.changedSinceShown }
        if original != nil {
            var backup = Self.backupURL(for: file, now: now)
            var n = 2
            while fm.fileExists(atPath: backup.path) { backup = Self.backupURL(for: file, now: now).appendingPathExtension("\(n)"); n += 1 }
            try fm.copyItem(at: file, to: backup)
        }
        if let edited {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try edited.write(to: file, options: .atomic)
        } else if original != nil {
            try fm.removeItem(at: file)
        }
    }
}
