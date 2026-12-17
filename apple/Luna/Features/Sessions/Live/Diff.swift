import Foundation

/// Changes as lines. Claude's Edit gives old and new text; Codex gives a
/// unified diff. Both end up the same way on screen.
enum Diff {
    /// Longest-common-subsequence line diff; the inputs are an edit's
    /// snippets, not whole files, so the quadratic table is fine.
    static func lines(old: String, new: String) -> [DiffLine] {
        let a = old.isEmpty ? [] : old.components(separatedBy: "\n")
        let b = new.isEmpty ? [] : new.components(separatedBy: "\n")
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var out: [DiffLine] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { out.append(DiffLine(mark: .same, text: a[i])); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { out.append(DiffLine(mark: .removed, text: a[i])); i += 1 }
            else { out.append(DiffLine(mark: .added, text: b[j])); j += 1 }
        }
        while i < a.count { out.append(DiffLine(mark: .removed, text: a[i])); i += 1 }
        while j < b.count { out.append(DiffLine(mark: .added, text: b[j])); j += 1 }
        return out
    }

    static func lines(unified: String) -> [DiffLine] {
        unified.components(separatedBy: "\n").compactMap { line in
            if line.hasPrefix("---") || line.hasPrefix("+++") || line.hasPrefix("diff ") || line.hasPrefix("index ") { return nil }
            if line.hasPrefix("@@") { return DiffLine(mark: .hunk, text: line) }
            if line.hasPrefix("+") { return DiffLine(mark: .added, text: String(line.dropFirst())) }
            if line.hasPrefix("-") { return DiffLine(mark: .removed, text: String(line.dropFirst())) }
            if line.hasPrefix(" ") { return DiffLine(mark: .same, text: String(line.dropFirst())) }
            return line.isEmpty ? nil : DiffLine(mark: .same, text: line)
        }
    }

    static func counts(_ lines: [DiffLine]) -> (added: Int, removed: Int) {
        (lines.filter { $0.mark == .added }.count, lines.filter { $0.mark == .removed }.count)
    }
}
