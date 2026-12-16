import Foundation

/// What each assistant message has said so far, kept as a length and a hash,
/// never the text. Claude hands a reply over twice: as pieces while it is
/// written, then whole once a block is done. A piece is always new; the whole
/// says only the tail the pieces missed, and nothing when it disagrees with
/// what was shown (no guessing which part is new). PandaCode's `text_stream.rs`.
struct TextStream {
    /// Messages remembered; the oldest is forgotten first.
    static let limit = 128

    private struct Said { var bytes: Int; var hash: UInt64 }
    private var said: [String: Said] = [:]
    private var order: [String] = []

    /// A piece of message `id`: shown as it is.
    mutating func delta(_ id: String, _ piece: String) -> String {
        var entry = said[id] ?? Said(bytes: 0, hash: Self.seed)
        entry.hash = Self.fold(piece.utf8, into: entry.hash)
        entry.bytes += piece.utf8.count
        remember(id, entry)
        return piece
    }

    /// Message `id` whole so far: what is left to show, "" when nothing is,
    /// nil when it does not continue what was shown.
    mutating func snapshot(_ id: String, _ whole: String) -> String? {
        let bytes = Array(whole.utf8)
        let entry = said[id] ?? Said(bytes: 0, hash: Self.seed)
        guard bytes.count >= entry.bytes, Self.fold(bytes[..<entry.bytes], into: Self.seed) == entry.hash else { return nil }
        let tail = bytes[entry.bytes...]
        remember(id, Said(bytes: bytes.count, hash: Self.fold(tail, into: entry.hash)))
        return String(decoding: tail, as: UTF8.self)
    }

    private mutating func remember(_ id: String, _ entry: Said) {
        if said.updateValue(entry, forKey: id) == nil { order.append(id) }
        if order.count > Self.limit { said[order.removeFirst()] = nil }
    }

    // FNV-1a, 64 bits: it folds byte by byte, so a hash grows with the text.
    private static let seed: UInt64 = 0xcbf2_9ce4_8422_2325
    private static func fold<S: Sequence>(_ bytes: S, into hash: UInt64) -> UInt64 where S.Element == UInt8 {
        bytes.reduce(hash) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }
}
