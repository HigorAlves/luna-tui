import CoreGraphics
import Foundation

/// One window going to one frame (y-down, the frame `SnapCoordinator.apply`
/// takes).
struct PlannedMove: Equatable, Sendable {
    var window: WorldSnapshot.Window
    var to: CGRect
}

/// What a plan does to the focus timer.
enum FocusStep: Equatable, Sendable {
    /// A focus of this many minutes (the Settings length when nil), putting
    /// this desk out instead of Settings' focus desk.
    case start(minutes: Int?, desk: UUID?)
    case stop
}

/// What Luna will do once the user confirms: shown first, line by line, with a
/// footprint for every move, and carried out only on ⏎ or Move them.
struct ActionPlan: Equatable, Sendable {
    var moves: [PlannedMove] = []
    var park: [WorldSnapshot.Window] = []
    /// The parked windows' tickets (`WorldSnapshot.Parked`): each found on
    /// the shelf as the run reaches it, not where the preview saw it.
    var bringBack: [Int] = []
    var focus: FocusStep?
    /// Save the windows as a desk: `.some(nil)` takes the next free name.
    var saveDesk: String?? = nil
    /// Undo the last group Luna moved.
    var undo = false
    /// One line per window, in the notch: "Safari → left half".
    var lines: [String] = []
    /// The buddy's line once it is done: "2 windows, side by side."
    var done: String
}

/// A choice Luna offers, keyed by its number.
struct AskOption: Equatable, Sendable {
    /// 1…4, the key that picks it.
    var id: Int
    var name: String
    var detail: String
    var thumbnail: Thumbnail
    /// What picking it adds to the request (`LunaRequest.merging`).
    var answer: LunaRequest

    /// The small picture beside a choice.
    enum Thumbnail: Equatable, Sendable {
        case style(LunaRequest.Style, count: Int, portrait: Bool)
        case desk(DeskSummary)
        case app(bundleId: String?)
        case zone(GridFrame)
    }
}

/// What Luna still needs to know, as up to four choices it built itself.
struct AskQuestion: Equatable, Sendable {
    var title: String
    var options: [AskOption]
    var hint = "Or say how"
    /// The request so far, which an answer is merged into.
    var request: LunaRequest
}

/// Something Luna will not do, and where the user can do it themselves.
struct Refusal: Equatable, Sendable {
    var message: String
    var whereToDoIt: String
}

/// What a request comes to against the world.
enum PlannerOutcome: Equatable, Sendable {
    case ask(AskQuestion)
    case plan(ActionPlan)
    case refuse(Refusal)
    /// Not an action: the chat answers it.
    case chat
    /// Nothing to do, and why: "There's only one display."
    case nothing(String)
}
