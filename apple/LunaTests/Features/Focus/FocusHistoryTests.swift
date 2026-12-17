import Testing
import Foundation
import CoreData
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign

/// Focus is kept as one record per session and read back per day: a second
/// Mac, or an iPhone, adds records of its own and the days still sum.
@MainActor
@Suite(.serialized)
struct FocusHistoryTests {

    private let today = "2026-01-01"

    private func store() throws -> LunaStore {
        try LunaStore(mode: .local(.testHost), inMemory: true)
    }

    @Test func twoSessionsReadBackAsOneDayFromAFreshContext() throws {
        let lunaStore = try store()
        let history = FocusHistory(context: ModelContext(lunaStore.container), device: "mac")
        history.record(minutes: 25, on: today, at: .now)
        history.record(minutes: 10, on: today, at: .now)

        let fresh = FocusHistory(context: ModelContext(lunaStore.container), device: "mac")
        #expect(fresh.store.days == [FocusDay(date: today, minutes: 35, sessions: 2)])
    }

    @Test func recordsFromAnotherDeviceSumIntoTheSameDay() throws {
        let lunaStore = try store()
        let history = FocusHistory(context: ModelContext(lunaStore.container), device: "mac")
        history.record(minutes: 25, on: today, at: .now)

        let phone = ModelContext(lunaStore.container)
        phone.insert(FocusSessionRecord(deviceId: "iphone", day: today, minutes: 15))
        try phone.save()
        history.reload()

        #expect(history.store.days == [FocusDay(date: today, minutes: 40, sessions: 2)])
    }

    /// A day imported whole from `focus.json` stands for all its sessions.
    @Test func aLegacyDayCountsAsAllItsSessions() throws {
        let lunaStore = try store()
        let context = ModelContext(lunaStore.container)
        context.insert(FocusSessionRecord(deviceId: "mac", day: today, minutes: 75, count: 3))
        try context.save()

        let history = FocusHistory(context: context, device: "mac")
        #expect(history.store.days == [FocusDay(date: today, minutes: 75, sessions: 3)])
    }

    @Test func nothingIsRecordedForNoTime() throws {
        let history = FocusHistory(context: ModelContext(try store().container), device: "mac")
        history.record(minutes: 0, on: today, at: .now)
        #expect(history.store.days.isEmpty)
    }

    /// iCloud brings another device's sessions in the background; the chart
    /// follows without a relaunch.
    @Test func aRemoteChangeReadsTheStoreAgain() async throws {
        let lunaStore = try store()
        let history = FocusHistory(context: ModelContext(lunaStore.container), device: "mac")
        let other = ModelContext(lunaStore.container)
        other.insert(FocusSessionRecord(deviceId: "iphone", day: today, minutes: 20))
        try other.save()
        #expect(history.store.days.isEmpty, "not read until told")

        NotificationCenter.default.post(name: .NSPersistentStoreRemoteChange, object: nil)
        #expect(history.store.days == [FocusDay(date: today, minutes: 20, sessions: 1)])
    }
}
