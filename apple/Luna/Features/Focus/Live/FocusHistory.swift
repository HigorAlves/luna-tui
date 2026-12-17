import Foundation
import CoreData
import Observation
import SwiftData

/// Focus history in `LunaStore`: one record per finished session, read back
/// per day as the `FocusStore` the ring, the chart and Home show. Records from
/// another device arrive through iCloud and are read again as they land.
@MainActor
@Observable
final class FocusHistory {
    private(set) var store = FocusStore()
    /// Today's and yesterday's sessions on the clock (an end less its
    /// minutes), for the timelines' focus red. An imported day has no time.
    private(set) var spans: [FocusBlocks.Span] = []

    @ObservationIgnored private(set) var context: ModelContext
    @ObservationIgnored private let device: String
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(context: ModelContext, device: String = DeviceIdentity.current.id) {
        self.context = context
        self.device = device
        reload()
        // Posted by the store's coordinator as iCloud's changes are merged,
        // on a queue of its own.
        observer = NotificationCenter.default.addObserver(forName: .NSPersistentStoreRemoteChange, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// A finished focus session, saved at once: a crash must not lose it.
    func record(minutes: Double, on day: String = FocusStore.dayString(from: Date()), at endedAt: Date = Date()) {
        guard minutes > 0 else { return }
        context.insert(FocusSessionRecord(deviceId: device, day: day, endedAt: endedAt, minutes: minutes))
        try? context.save()
        reload()
    }

    /// The records' spans from yesterday on, oldest first.
    nonisolated static func spans(_ records: [FocusSessionRecord], now: Date) -> [FocusBlocks.Span] {
        let since = now.addingTimeInterval(-2 * 86_400)
        return records.filter { $0.count == 1 && $0.endedAt > since && $0.minutes > 0 }
            .map { FocusBlocks.Span(start: $0.endedAt.addingTimeInterval(-$0.minutes * 60), end: $0.endedAt) }
            .sorted { $0.start < $1.start }
    }

    /// `LunaStore` was reopened (the iCloud switch): read the new one.
    func rebind(to context: ModelContext) {
        self.context = context
        reload()
    }

    /// Reads every record again. Leaves `store` alone when nothing changed,
    /// so a remote change elsewhere in the store redraws no chart.
    func reload() {
        let records = (try? context.fetch(FetchDescriptor<FocusSessionRecord>())) ?? []
        let read = FocusStore(records: records)
        if read != store { store = read }
        let spans = Self.spans(records, now: Date())
        if spans != self.spans { self.spans = spans }
    }
}
