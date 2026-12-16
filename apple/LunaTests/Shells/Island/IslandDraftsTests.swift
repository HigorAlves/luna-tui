import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// What the user typed outlives the tab it was typed on: a tab is unmounted
/// while another shows, and `@State` would go with it.
@MainActor
@Suite
struct IslandDraftsTests {

    // MARK: - A round trip between tabs

    @Test func aChatDraftSurvivesLeavingTheTabAndComingBack() {
        let drafts = IslandDrafts()
        var mount = IslandMount(showing: .prompt)
        drafts.chat = "what does this function ret"

        mount.show(.inbox)
        mount.settle()
        #expect(!mount.views.contains(.prompt), "the chat is unmounted: nothing of its own state is left")

        mount.show(.prompt)
        #expect(mount.views.contains(.prompt))
        #expect(drafts.chat == "what does this function ret")
    }

    /// What `@` picked into a session's message stays with that session's draft.
    @Test func aSessionsMentionsSurviveLeavingTheTab() {
        let drafts = IslandDrafts()
        let m = SessionMention(token: "LUNA-14", ref: .task(UUID()))
        drafts.setMessage("look at @LUNA-14", to: "s1")
        drafts.setMentions([m], for: "s1")
        #expect(drafts.mentions(for: "s1") == [m])
        #expect(drafts.mentions(for: "s2").isEmpty, "another session's draft has its own")
        drafts.setMentions([], for: "s1")
        #expect(drafts.mentions(for: "s1").isEmpty)
    }

    /// Typed text bound to a view's own `$state` is lost with the view. Every
    /// field under the island binds a draft instead.
    @Test func noIslandFieldKeepsItsTextInTheViewsOwnState() throws {
        let files = LunaSources.islandViews
        #expect(files.count > 15)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for line in source.split(separator: "\n") where line.contains("text: $") {
                #expect(line.contains("text: $drafts."), "\(file.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))")
            }
            #expect(!source.contains("@State private var typed"), "\(file.lastPathComponent)")
        }
    }

    // MARK: - Mail

    @Test func anEmailStartsWithItsFilesNameAsTheSubject() {
        let drafts = IslandDrafts()
        drafts.beginMail(forFile: "contract.pdf")
        #expect(drafts.mail.subject == "contract.pdf")
        #expect(drafts.mail.to.isEmpty && drafts.mail.body.isEmpty)
    }

    /// Cancel, then Email again: the composer is a new view, the email is not.
    @Test func comingBackToTheSameFileFindsWhatWasWritten() {
        let drafts = IslandDrafts()
        drafts.beginMail(forFile: "contract.pdf")
        drafts.mail.to = "ana@example.com"
        drafts.mail.subject = "The contract"
        drafts.mail.body = "As discussed."
        drafts.mail.status = "Set sender address in Settings."

        drafts.beginMail(forFile: "contract.pdf")
        #expect(drafts.mail.to == "ana@example.com")
        #expect(drafts.mail.subject == "The contract")
        #expect(drafts.mail.body == "As discussed.")
        #expect(drafts.mail.status == "Set sender address in Settings.")
    }

    @Test func anotherFileStartsAnotherEmail() {
        let drafts = IslandDrafts()
        drafts.beginMail(forFile: "contract.pdf")
        drafts.mail.to = "ana@example.com"
        drafts.beginMail(forFile: "invoice.pdf")
        #expect(drafts.mail.to.isEmpty)
        #expect(drafts.mail.subject == "invoice.pdf")
    }

    /// The fields stay as written while the composer fades out, and the next
    /// email starts empty even for the same file.
    @Test func aSentEmailIsNotOfferedAgain() {
        let drafts = IslandDrafts()
        drafts.beginMail(forFile: "contract.pdf")
        drafts.mail.to = "ana@example.com"
        drafts.mailSent()
        #expect(drafts.mail.to == "ana@example.com", "still on screen for the length of its fade")

        drafts.beginMail(forFile: "contract.pdf")
        #expect(drafts.mail.to.isEmpty)
        #expect(drafts.mail.subject == "contract.pdf")
    }

    @Test func anEmailWithNoFileStartsEmpty() {
        let drafts = IslandDrafts()
        drafts.beginMail(forFile: nil)
        let mail = drafts.mail
        #expect(mail.to.isEmpty && mail.subject.isEmpty && mail.body.isEmpty && mail.status.isEmpty)
    }

    // MARK: - Answers

    /// The moment and the session view answer the same question, and either
    /// may be unmounted while the other shows.
    @Test func anAnswerBelongsToItsQuestion() {
        let drafts = IslandDrafts()
        drafts.setAnswer("the second o", to: "luna·Which layout?")
        #expect(drafts.answer(to: "luna·Which layout?") == "the second o")
        #expect(drafts.answer(to: "korus·Run the migration?").isEmpty, "another question starts empty")

        drafts.setAnswer("", to: "luna·Which layout?")
        #expect(drafts.answer(to: "luna·Which layout?").isEmpty)
    }

    // MARK: - Sessions

    /// One composer used to hold one text whichever session it showed.
    @Test func aMessageBelongsToItsSession() {
        let drafts = IslandDrafts()
        drafts.setMessage("run the tests again", to: "a")
        drafts.setMessage("and commit", to: "b")
        #expect(drafts.message(to: "a") == "run the tests again")
        #expect(drafts.message(to: "b") == "and commit")
        #expect(drafts.message(to: "c").isEmpty)

        drafts.setMessage("", to: "a")
        #expect(drafts.message(to: "a").isEmpty)
        #expect(drafts.message(to: "b") == "and commit")
    }

    // MARK: - Picks

    @Test func whatIsTickedBelongsToOneQuestion() {
        let drafts = IslandDrafts()
        drafts.togglePick("API", for: "q#0")
        drafts.togglePick("iOS", for: "q#0")
        drafts.togglePick("API", for: "q#0")
        #expect(drafts.picks(for: "q#0") == ["iOS"])
        #expect(drafts.picks(for: "q#1").isEmpty, "the next question starts with nothing ticked")
        drafts.togglePick("Now", for: "q#1")
        #expect(drafts.picks(for: "q#0").isEmpty, "only one question waits at a time")
    }

    private var repoRoot: String {
        // LunaTests/Models/IslandDraftsTests.swift -> apple/, the Xcode project root
        LunaSources.appRoot
            .path
    }
}
