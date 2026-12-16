import Foundation
import SwiftData

/// A saved desk: where every window was, on which displays, under a name and
/// optionally a ⌃⌥ digit. Its windows are `DeskWindowRecord`s it owns.
///
/// Apps and frames only — never a window title (see CLAUDE.md, Snapping).
/// CloudKit's rules: every property defaulted, nothing unique, the
/// relationship optional.
@Model
final class DeskRecord {
    var id: UUID = UUID()
    var name: String = ""
    /// 1–9 for ⌃⌥1…⌃⌥9; 0 for a desk with no key.
    var slot: Int = 0
    /// `DisplayShape.signature` of the displays it was saved on.
    var displayShape: String = ""
    /// Whether putting it back opens the apps that are not running.
    var openMissingApps: Bool = false
    /// Whether Up next offers it when these displays connect.
    var offerOnConnect: Bool = false
    var createdAt: Date = Date.distantPast
    @Relationship(deleteRule: .cascade, inverse: \DeskWindowRecord.desk)
    var windows: [DeskWindowRecord]? = []

    init(name: String = "", slot: Int = 0, displayShape: String = "",
         openMissingApps: Bool = false, offerOnConnect: Bool = false, createdAt: Date = .distantPast) {
        self.name = name
        self.slot = slot
        self.displayShape = displayShape
        self.openMissingApps = openMissingApps
        self.offerOnConnect = offerOnConnect
        self.createdAt = createdAt
    }
}
