import Foundation
import SwiftData

/// One day's writing on one device: fixes taken, rewrites kept, time talked.
///
/// CloudKit's rules: every property defaulted, nothing unique.
@Model
final class WritingActivityRecord {
    var id: UUID = UUID()
    var deviceId: String = ""
    /// `yyyy-MM-dd` in the recording device's calendar.
    var day: String = ""
    var fixesTaken: Int = 0
    var rewrites: Int = 0
    var secondsTalked: Double = 0

    init(deviceId: String, day: String) {
        self.deviceId = deviceId
        self.day = day
    }
}
