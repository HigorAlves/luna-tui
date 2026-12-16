import Foundation
import SwiftData

/// Fixes of one rule taken on one day, on one device: what the coach counts.
/// The user's text is never kept; one short example only when they allow it.
///
/// CloudKit's rules: every property defaulted, nothing unique.
@Model
final class WritingPatternRecord {
    var id: UUID = UUID()
    /// `DeviceIdentity` of the device that recorded it.
    var deviceId: String = ""
    /// `yyyy-MM-dd` in the recording device's calendar.
    var day: String = ""
    /// The rule in a few stable words ("since or for").
    var rule: String = ""
    /// `FixKind`'s raw value.
    var kind: String = ""
    var count: Int = 0
    /// One sentence of the user's, only with Settings → Writing → Keep short examples on.
    var example: String = ""

    init(deviceId: String, day: String, rule: String, kind: String, count: Int, example: String = "") {
        self.deviceId = deviceId
        self.day = day
        self.rule = rule
        self.kind = kind
        self.count = count
        self.example = example
    }
}
