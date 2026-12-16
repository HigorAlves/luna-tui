import Testing
import Foundation
@testable import LunaMachine

@Suite("The review you left on a PR")
struct MyReviewTests {
    /// The fixture's first PR, with extra fields spliced in.
    private func pull(adding extra: String) throws -> MachinePullRequest {
        let text = try String(contentsOf: Bundle.module.url(forResource: "prs", withExtension: "json", subdirectory: "Fixtures")!, encoding: .utf8)
        let data = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        var first = (data["prs"] as! [[String: Any]])[0]
        let more = try JSONSerialization.jsonObject(with: Data(("{" + extra + "}").utf8)) as! [String: Any]
        first.merge(more) { _, new in new }
        return try JSONDecoder().decode(MachinePullRequest.self, from: JSONSerialization.data(withJSONObject: first))
    }

    @Test func readsYourReviewAndTheNewCommits() throws {
        let p = try pull(adding: #""myReview":{"state":"COMMENTED","submittedAt":"2026-12-11T09:00:00Z"},"updatedSinceMyReview":true"#)
        #expect(p.myReview == MyReview(state: .commented, submittedAt: "2026-12-11T09:00:00Z"))
        #expect(p.updatedSinceMyReview == true)
    }

    @Test func aMachineThatSaysNothingReadsAsNoReview() throws {
        let p = try pull(adding: "")
        #expect(p.myReview == nil)
        #expect(p.updatedSinceMyReview == nil)
    }

    @Test func aNullReviewAndAStateThisBuildDoesNotKnow() throws {
        #expect(try pull(adding: #""myReview":null,"updatedSinceMyReview":false"#).myReview == nil)
        let p = try pull(adding: #""myReview":{"state":"PENDING","submittedAt":"2026-12-11T09:00:00Z"}"#)
        #expect(p.myReview?.state == .unknown)
    }
}
