import Foundation

/// A JSON text read for where each value sits, so entries can be cut out of
/// a file that is the user's (`~/.claude/settings.json`) with every other
/// byte left as it was: key order, spacing, `/` escaped or not. Only what
/// cutting needs; `JSONSerialization` still says what the values are.
public enum JSONSpans {
    /// A value and where it sits, as byte offsets into the UTF-8 text.
    public indirect enum Node {
        case object(Range<Int>, [Member])
        case array(Range<Int>, [Node])
        case scalar(Range<Int>)

        public var range: Range<Int> {
            switch self {
            case .object(let r, _), .array(let r, _), .scalar(let r): r
            }
        }
    }

    /// One `"key": value`: its range runs from the key's quote to the value's end.
    public struct Member {
        public let key: String
        public let range: Range<Int>
        public let value: Node
    }

    public struct Malformed: Error { public init() {} }

    /// The whole text as one value, with nothing but whitespace around it.
    public static func parse(_ bytes: [UInt8]) throws -> Node {
        var reader = Reader(bytes: bytes)
        reader.skipSpace()
        let node = try reader.value()
        reader.skipSpace()
        guard reader.at == bytes.count else { throw Malformed() }
        return node
    }

    /// The cuts that take the items at `removed` out of a container whose
    /// items sit at `items`, with the commas and spacing that went with them,
    /// so what is left reads as written. All of them: the container is left
    /// empty (`{}`, `[]`).
    public static func cuts(container: Range<Int>, items: [Range<Int>], removed: Set<Int>) -> [Range<Int>] {
        let kept = items.indices.filter { !removed.contains($0) }
        guard !removed.isEmpty else { return [] }
        guard let lastKept = kept.last else { return [(container.lowerBound + 1)..<(container.upperBound - 1)] }
        var out: [Range<Int>] = []
        // Each one before the last kept item goes with what follows it, up to the next item.
        for i in items.indices where removed.contains(i) && i < lastKept {
            out.append(items[i].lowerBound..<items[i + 1].lowerBound)
        }
        // The ones after it go together, with the comma that ended the last kept one.
        if let lastRemoved = removed.max(), lastRemoved > lastKept {
            out.append(items[lastKept].upperBound..<items[lastRemoved].upperBound)
        }
        return out
    }

    /// `bytes` without `cuts`, which must not overlap.
    public static func cutting(_ bytes: [UInt8], _ cuts: [Range<Int>]) -> [UInt8] {
        var out = bytes
        for cut in cuts.sorted(by: { $0.lowerBound > $1.lowerBound }) { out.removeSubrange(cut) }
        return out
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0

        mutating func skipSpace() {
            while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 }
        }

        mutating func value() throws -> Node {
            guard at < bytes.count else { throw Malformed() }
            switch bytes[at] {
            case UInt8(ascii: "{"): return try object()
            case UInt8(ascii: "["): return try array()
            case UInt8(ascii: "\""): return .scalar(try string())
            default:
                let start = at
                while at < bytes.count, ![UInt8(ascii: ","), UInt8(ascii: "]"), UInt8(ascii: "}"), 0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) {
                    at += 1
                }
                guard at > start else { throw Malformed() }
                return .scalar(start..<at)
            }
        }

        mutating func string() throws -> Range<Int> {
            let start = at
            at += 1
            while at < bytes.count {
                switch bytes[at] {
                case UInt8(ascii: "\\"): at += 2
                case UInt8(ascii: "\""): at += 1; return start..<at
                default: at += 1
                }
            }
            throw Malformed()
        }

        mutating func object() throws -> Node {
            let start = at
            at += 1
            var members: [Member] = []
            skipSpace()
            if at < bytes.count, bytes[at] == UInt8(ascii: "}") { at += 1; return .object(start..<at, []) }
            while true {
                skipSpace()
                guard at < bytes.count, bytes[at] == UInt8(ascii: "\"") else { throw Malformed() }
                let keyRange = try string()
                guard let key = (try? JSONSerialization.jsonObject(with: Data(bytes[keyRange]), options: .fragmentsAllowed)) as? String
                else { throw Malformed() }
                skipSpace()
                guard at < bytes.count, bytes[at] == UInt8(ascii: ":") else { throw Malformed() }
                at += 1
                skipSpace()
                let v = try value()
                members.append(Member(key: key, range: keyRange.lowerBound..<v.range.upperBound, value: v))
                skipSpace()
                guard at < bytes.count else { throw Malformed() }
                if bytes[at] == UInt8(ascii: ",") { at += 1; continue }
                guard bytes[at] == UInt8(ascii: "}") else { throw Malformed() }
                at += 1
                return .object(start..<at, members)
            }
        }

        mutating func array() throws -> Node {
            let start = at
            at += 1
            var elements: [Node] = []
            skipSpace()
            if at < bytes.count, bytes[at] == UInt8(ascii: "]") { at += 1; return .array(start..<at, []) }
            while true {
                skipSpace()
                elements.append(try value())
                skipSpace()
                guard at < bytes.count else { throw Malformed() }
                if bytes[at] == UInt8(ascii: ",") { at += 1; continue }
                guard bytes[at] == UInt8(ascii: "]") else { throw Malformed() }
                at += 1
                return .array(start..<at, elements)
            }
        }
    }
}
