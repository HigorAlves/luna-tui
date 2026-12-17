import Foundation

/// Text from outside the machine (a ticket, a fact, a log) as it can be drawn: no control character, and
/// nothing that reorders what is read.
public enum OpsText {
    /// On one line, at most `max` characters.
    public static func line(_ text: String, max: Int = .max) -> String {
        let flat = String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.isWhitespace || $0 == "\t" ? " " : $0 }.filter(isDrawn)))
            .split(separator: " ").joined(separator: " ")
        return flat.count <= max ? flat : flat.prefix(Swift.max(0, max - 1)) + "…"
    }

    /// With its lines.
    public static func block(_ text: String) -> String {
        String(String.UnicodeScalarView(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.filter { $0 == "\n" || $0 == "\t" || isDrawn($0) }))
    }

    private static func isDrawn(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .control, .surrogate, .privateUse, .unassigned: false
        // The bidirectional marks and isolates; a joiner of an emoji or a script stays.
        case .format: !(0x202A...0x202E).contains(s.value) && !(0x2066...0x2069).contains(s.value) && ![0x200E, 0x200F, 0x061C, 0xFEFF].contains(s.value)
        default: true
        }
    }

    /// "change_evidence" as "Change evidence".
    public static func words(_ code: String) -> String {
        let flat = line(code.replacingOccurrences(of: "_", with: " "))
        return flat.prefix(1).uppercased() + flat.dropFirst()
    }

    /// "a", "a and b", "a, b and c".
    public static func list(_ parts: [String]) -> String {
        guard let last = parts.last, parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + last
    }

    /// "1 report", "3 reports".
    public static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    /// Only a web link is one to open.
    static func link(_ text: String?) -> URL? {
        text.flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host() != nil ? $0 : nil }
    }

    static func matches(_ query: String, _ texts: [String]) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty || texts.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// A repository as the machine names it: "github.com/acme/app", or, until every route has moved (B7), the
/// checkout's folder where the machine runs. The folder goes back as it came and is never shown.
public struct OpsRepo: Hashable, Sendable, Identifiable, Comparable {
    public let raw: String
    public var id: String { raw }

    public init(_ raw: String) { self.raw = raw }

    public var isFolder: Bool { raw.hasPrefix("/") }

    /// "acme/app", or the folder's name.
    public var label: String {
        let parts = raw.split(separator: "/").map(String.init)
        let name = isFolder ? parts.last ?? raw : parts.count == 3 ? parts.suffix(2).joined(separator: "/") : raw
        return OpsText.line(name, max: 80)
    }

    /// What a route's body names it as: `repo`, or the key the route of today takes a folder under.
    func body(folderKey: String) -> [String: WireValue] { [isFolder ? folderKey : "repo": .string(raw)] }

    public static func < (a: OpsRepo, b: OpsRepo) -> Bool { a.label.localizedStandardCompare(b.label) == .orderedAscending }
}

extension OpsRepo: Codable {
    public init(from decoder: Decoder) throws { raw = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(raw) }
}

/// A list's section.
public struct OpsSection<Item: Equatable & Sendable>: Equatable, Sendable, Identifiable {
    public let title: String
    public let items: [Item]
    public var id: String { title }
}
