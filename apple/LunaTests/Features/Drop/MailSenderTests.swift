import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// How the island's email leaves: Mail's script.
struct MailSenderTests {

    private let message = MailSender.Message(to: "ada@example.com", subject: "Notes",
                                             body: "Line one\nLine \"two\"", attachment: nil)

    #if !APPSTORE
    @Test func mailsScriptQuotesWhatTheUserTyped() {
        let script = MailSender.appleScript(for: message, attaching: URL(filePath: "/tmp/a \"b\".pdf"))
        #expect(script.contains(#"{subject:"Notes", visible:false}"#))
        #expect(script.contains(#""Line one" & linefeed & "Line \"two\"" & return & return"#))
        #expect(script.contains(#"{address:"ada@example.com"}"#))
        #expect(script.contains(#"POSIX file "/tmp/a \"b\".pdf""#))
        #expect(script.contains("send draft"))
    }

    @Test func mailsScriptLeavesOutAnAttachmentItDoesNotHave() {
        #expect(!MailSender.appleScript(for: message, attaching: nil).contains("attachment"))
    }
    #endif
}
