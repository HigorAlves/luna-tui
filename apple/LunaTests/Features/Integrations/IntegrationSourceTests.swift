import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Covers the sources ported onto `IntegrationDriver`. Everything here was unreachable before the seam existed: the parsing
/// was in `private` instance methods behind a `URLSession.dataTask`.
@MainActor
@Suite(.serialized)
struct IntegrationSourceTests {

    private nonisolated func json(_ s: String) -> Data { Data(s.utf8) }

    // MARK: - Schedules

    @Test func theVercelSourceKeepsItsOwnSchedule() {
        #expect(VercelSource.startDelay == 5)
        #expect(VercelSource.interval == 30)
    }

    // MARK: - Vercel

    @Test func vercelKeepsOnlyTerminalDeployments() throws {
        let list = try #require(VercelSource.deployments(from: json("""
        {"deployments":[
          {"uid":"a","name":"app","state":"BUILDING","createdAt":1000},
          {"uid":"b","name":"app","state":"READY","createdAt":2000},
          {"uid":"c","name":"app","state":"ERROR","createdAt":3000},
          {"uid":"d","name":"app","state":"QUEUED","createdAt":4000}]}
        """)))
        #expect(list.map(\.id) == ["b", "c"])
    }

    @Test func vercelTreatsAnAllInFlightResponseAsNothingNewRatherThanEmpty() {
        // nil tells the driver to leave the last good list alone.
        #expect(VercelSource.deployments(from: json("""
        {"deployments":[{"uid":"a","name":"app","state":"BUILDING","createdAt":1}]}
        """)) == nil)
    }

    /// One deployment, read the way a poll reads it.
    private func deployment(_ fields: String) throws -> VercelDeployment {
        try #require(VercelSource.deployments(from: json(#"{"deployments":[{\#(fields)}]}"#))?.first)
    }

    @Test func vercelReadsCommitMetadataFromAnyGitProvider() throws {
        let gitlab = try deployment(#""uid":"g","name":"app","state":"READY","createdAt":1000,"meta":{"gitlabCommitMessage":"fix it","gitlabCommitRef":"main","gitlabProjectId":12}"#)
        #expect(gitlab.commitMessage == "fix it")
        #expect(gitlab.branch == "main")

        let bitbucket = try deployment(#""uid":"b","name":"app","state":"READY","createdAt":1000,"meta":{"bitbucketCommitMessage":"ship","bitbucketBranch":"dev"}"#)
        #expect(bitbucket.commitMessage == "ship")
        #expect(bitbucket.branch == "dev")
    }

    @Test func vercelConvertsMillisecondTimestamps() throws {
        let d = try deployment(#""uid":"a","name":"app","state":"READY","createdAt":1700000000000"#)
        #expect(d.createdAt.timeIntervalSince1970 == 1_700_000_000)
    }

    @Test func vercelMapsStateOntoTheStatusLabel() throws {
        func make(_ state: String) throws -> VercelDeployment {
            try deployment(#""uid":"a","name":"n","state":"\#(state)","createdAt":0"#)
        }
        #expect(try make("READY").statusLabel == "Ready")
        #expect(try make("CANCELED").statusLabel == "Canceled")
        #expect(try make("ERROR").statusLabel == "Error")
        #expect(try make("READY").isSuccess == true)
    }

    @Test func vercelListsProjectNamesForTheFilterSorted() {
        #expect(VercelSource.projectNames(from: json(#"{"projects":[{"name":"web"},{"id":"no-name"},{"name":"api"}]}"#)) == ["api", "web"])
        #expect(VercelSource.projectNames(from: json("not json")).isEmpty)
    }

    // MARK: - A result that changes nothing

    /// Two polls in a row usually bring back the same list. Writing it again
    /// would notify every observer of it for nothing.
    @Test func anUnchangedVercelListIsNotWrittenAgain() throws {
        let state = IslandState.shared
        let saved = (state.vercelDeployments, state.vercelLoaded, state.activeIntegrations)
        defer { (state.vercelDeployments, state.vercelLoaded, state.activeIntegrations) = saved }
        state.activeIntegrations = []   // not followed: a deployment makes no sound here

        let list = try #require(VercelSource.deployments(from: json("""
        {"deployments":[{"uid":"same","name":"app","state":"READY","createdAt":2000}]}
        """)))
        VercelSource.apply(list)

        let told = Told()
        withObservationTracking {
            _ = state.vercelDeployments
            _ = state.vercelLoaded
        } onChange: { told.set() }
        VercelSource.apply(list)

        #expect(told.isSet == false)
        #expect(state.vercelDeployments == list)
    }

    @Test func aNon200OnTheFirstRequestSurfacesAsAStatusError() async {
        let fetch = IntegrationFetch { _ in (Data(), 401) }
        await #expect(throws: IntegrationError.self) {
            _ = try await VercelSource.load(token: "t", fetch: fetch)
        }
    }
}

/// Carries "an observer was told" out of `withObservationTracking`'s `@Sendable` closure.
private final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
