import AppKit
import BuddyEngine

/// What can happen to a dropped file, in the order offered: a running
/// session first, then asking the buddy, then email. The canvas and the
/// SwiftUI fallback both draw this list (docs/design/island/island-redesign.html, "Drop").
enum DropChoice: Equatable {
    case sendTo(String)
    case ask(String)
    case email

    var label: String {
        switch self {
        case .sendTo(let session): "Send to \(Self.short(session))"
        case .ask(let buddy): "Ask \(buddy) about it"
        case .email: "Email it"
        }
    }

    static func options(session: String?, buddy: BuddyID) -> [DropChoice] {
        (session.map { [.sendTo($0)] } ?? []) + [.ask(buddy.displayName), .email]
    }

    /// The pills' rectangles in the island, left to right from the text's edge.
    static func layout(_ options: [DropChoice], x: CGFloat = 114, y: CGFloat = 113) -> [CGRect] {
        let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        var left = x
        return options.map { option in
            let width = ceil((option.label as NSString).size(withAttributes: [.font: font]).width) + 28
            defer { left += width + 8 }
            return CGRect(x: left, y: y, width: width, height: 26)
        }
    }

    /// A session's name, short enough for a pill.
    private static func short(_ name: String) -> String {
        name.count <= 16 ? name : String(name.prefix(15)) + "…"
    }
}
