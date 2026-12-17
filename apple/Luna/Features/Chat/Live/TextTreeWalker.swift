import Foundation

/// An element of a window's tree, as the walker reads it: an AX element in the
/// app, plain values in tests, so what is read and what is skipped is decided in
/// one pure place.
protocol TextNode {
    var role: String { get }
    var subrole: String? { get }
    /// The element's own text (its value, or a title for a link or heading).
    var text: String? { get }
    var children: [Self] { get }
}

/// Reads a window's text off its element tree, depth first in reading order.
///
/// A secure text field is never read, nor anything under it, whether the app
/// says so by role or by subrole: a password must not reach a prompt even when
/// an app draws its field oddly. The walk stops at a node, character or depth
/// limit, so a huge page costs a bounded number of AX calls, and says it did.
enum TextTreeWalker {

    struct Limits: Sendable {
        var nodes = 4_000
        var characters = 60_000
        var depth = 40
    }

    /// The roles whose own text is the window's text. A button's or a menu's
    /// title is chrome, not content.
    static let textRoles: Set<String> = ["AXStaticText", "AXTextArea", "AXTextField", "AXHeading", "AXLink", "AXCell"]
    static let secure = "AXSecureTextField"

    static func collect<N: TextNode>(_ root: N, limits: Limits = .init()) -> (text: String, cut: Bool) {
        var walk = Walk(limits: limits)
        walk.visit(root, depth: 0)
        return (walk.pieces.joined(separator: "\n"), walk.cut)
    }

    private struct Walk {
        let limits: Limits
        var pieces: [String] = []
        var visited = 0
        var characters = 0
        var cut = false

        init(limits: Limits) { self.limits = limits }

        mutating func visit<N: TextNode>(_ node: N, depth: Int) {
            guard !cut else { return }
            guard node.role != TextTreeWalker.secure, node.subrole != TextTreeWalker.secure else { return }
            guard depth <= limits.depth, visited < limits.nodes else { cut = true; return }
            visited += 1

            // A node whose own text was read is not descended: its children
            // (a link's static text) hold the same words again.
            if TextTreeWalker.textRoles.contains(node.role),
               let text = node.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                take(text)
                return
            }
            for child in node.children { visit(child, depth: depth + 1) }
        }

        /// Keeps a piece, or the part of it that fits the character limit
        /// (the joining newline counts too).
        mutating func take(_ text: String) {
            let joiner = pieces.isEmpty ? 0 : 1
            let room = limits.characters - characters - joiner
            guard room > 0 else { cut = true; return }
            let piece = text.count > room ? String(text.prefix(room)) : text
            pieces.append(piece)
            characters += piece.count + joiner
            if piece.count < text.count { cut = true }
        }
    }
}
