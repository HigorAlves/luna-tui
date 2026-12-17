import FoundationModels

/// What the user asked Luna to do, as Apple's model reads it: every field
/// optional, so what was not said stays open and `RequestPlanner` asks for it.
/// Never more than the user said: a model that guesses a missing app would
/// move the wrong window.
///
/// Codable as well, because Claude's forced tool call decodes into it when the
/// router picks Claude to understand a request.
@Generable
struct LunaRequest: Equatable, Sendable, Codable {

    @Generable
    enum Intent: String, CaseIterable, Codable, Sendable {
        case arrange, snap, otherDisplay, putBackDesk, saveDesk, park, bringBack, startFocus, stopFocus, undo
        /// Not an action: the chat answers it.
        case question
        /// Something Luna never does (`Forbidden`).
        case forbidden
    }

    @Generable
    enum Scope: String, CaseIterable, Codable, Sendable { case thisDisplay, allDisplays }

    @Generable
    enum Style: String, CaseIterable, Codable, Sendable { case oneInFront, evenGrid, sideBySide }

    /// The 18 grid sizes, named as `SnapCommand.ID` names them, so a zone is
    /// a command's target without a table between them.
    @Generable
    enum Zone: String, CaseIterable, Codable, Sendable {
        case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight
        case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds
        case wideCenter, leftSidebar, rightSidebar, maximize, center

        /// The snapping command landing a window here. Every raw value is an
        /// `ID`'s; `LunaRequestTests` pins that the two lists match.
        var command: SnapCommand.ID { SnapCommand.ID(rawValue: rawValue)! }
    }

    /// What Luna is asked but never does: approving a Claude Code permission,
    /// sending email, closing, quitting or deleting, typing into an app. The
    /// planner refuses each with where to do it instead.
    @Generable
    enum Forbidden: String, CaseIterable, Codable, Sendable { case approve, email, closeQuitDelete, typeIntoApp }

    @Guide(description: "What the user wants done. question when they ask something rather than ask for an action.")
    var intent: Intent?
    @Guide(description: "Which displays, only when the user said.")
    var scope: Scope?
    @Guide(description: "How to arrange, only when the user said.")
    var style: Style?
    @Guide(description: "The one app whose window to move, only when named.")
    var app: String?
    @Guide(description: "Where that window goes, only when said.")
    var zone: Zone?
    @Guide(description: "A saved desk, by name, only when named.")
    var desk: String?
    @Guide(description: "Apps to park or bring back, only when named.")
    var apps: [String]?
    @Guide(description: "Focus length in minutes, only when said.")
    var minutes: Int?
    @Guide(description: "What was asked that Luna never does.")
    var forbidden: Forbidden?

    // Written out: tests and the planner build requests by hand, naming only
    // the fields that were said.
    init(intent: Intent? = nil, scope: Scope? = nil, style: Style? = nil, app: String? = nil, zone: Zone? = nil,
         desk: String? = nil, apps: [String]? = nil, minutes: Int? = nil, forbidden: Forbidden? = nil) {
        self.intent = intent
        self.scope = scope
        self.style = style
        self.app = app
        self.zone = zone
        self.desk = desk
        self.apps = apps
        self.minutes = minutes
        self.forbidden = forbidden
    }

    /// Something for Luna to do, rather than a question for the chat or a
    /// request it refuses.
    var isAction: Bool { intent.map { $0 != .question && $0 != .forbidden } ?? false }

    /// An answer to one of Luna's questions, over what was asked: what the
    /// answer says wins, the rest is kept. The asked intent stays, since an
    /// answer like "side by side" reads as a question on its own; only an
    /// open or question intent takes the answer's.
    func merging(_ answer: LunaRequest) -> LunaRequest {
        var merged = self
        if intent == nil || intent == .question, let said = answer.intent { merged.intent = said }
        merged.scope = answer.scope ?? scope
        merged.style = answer.style ?? style
        merged.app = answer.app ?? app
        merged.zone = answer.zone ?? zone
        merged.desk = answer.desk ?? desk
        merged.apps = answer.apps ?? apps
        merged.minutes = answer.minutes ?? minutes
        merged.forbidden = answer.forbidden ?? forbidden
        return merged
    }
}
