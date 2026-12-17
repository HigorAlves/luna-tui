import Foundation
import SwiftData

/// One finished focus session. The day's totals the chart and the streak read
/// are summed from these, so two devices focusing never write the same record.
///
/// CloudKit's rules: every property defaulted, nothing unique.
@Model
final class FocusSessionRecord {
    var id: UUID = UUID()
    /// `DeviceIdentity` of the device that recorded it.
    var deviceId: String = ""
    /// `yyyy-MM-dd` in the recording device's calendar.
    var day: String = ""
    var endedAt: Date = Date.distantPast
    var minutes: Double = 0
    /// Sessions this record stands for: more than one only for a day
    /// imported whole from `focus.json`.
    var count: Int = 1

    init(id: UUID = UUID(), deviceId: String, day: String, endedAt: Date = .distantPast,
         minutes: Double, count: Int = 1) {
        self.id = id
        self.deviceId = deviceId
        self.day = day
        self.endedAt = endedAt
        self.minutes = minutes
        self.count = count
    }
}
