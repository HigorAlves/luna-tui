import AppKit

/// Sends the email written in the island through Mail — which sends it
/// directly in the direct build, and opens a composer the user sends from in
/// the App Store build, where Mail cannot be scripted.
///
/// Called only from the composer's Send button: nothing here sends on its own.
enum MailSender {
    struct Message: Sendable {
        var to: String
        var subject: String
        var body: String
        var attachment: URL?
    }

    // MARK: - Mail

    /// Hands the email to Mail. Nil when it went; otherwise what to tell the user.
    @MainActor
    static func handToMail(_ message: Message) -> String? {
        let file = message.attachment.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        #if APPSTORE
        guard let composer = NSSharingService(named: .composeEmail) else { return "Mail not available." }
        composer.recipients = [message.to]
        composer.subject = message.subject
        composer.perform(withItems: [message.body.isEmpty ? " " : message.body] + (file.map { [$0] } ?? []))
        return nil
        #else
        var failure: NSDictionary?
        NSAppleScript(source: appleScript(for: message, attaching: file))?.executeAndReturnError(&failure)
        guard let failure else { return nil }
        return "Mail error: " + (failure[NSAppleScript.errorMessage] as? String ?? "unknown")
        #endif
    }

    #if !APPSTORE
    /// The script that has Mail write and send the email.
    static func appleScript(for message: Message, attaching file: URL?) -> String {
        let quoted = { (text: String) in
            "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
        }
        // Line breaks go in as Mail's own `linefeed`; two returns after the
        // text keep the attachment below it.
        let paragraphs = message.body.split(separator: "\n", omittingEmptySubsequences: false)
        let content = paragraphs.map { quoted(String($0)) }.joined(separator: " & linefeed & ") + " & return & return"
        var script = [
            "tell application \"Mail\"",
            "    set draft to make new outgoing message with properties {subject:\(quoted(message.subject)), visible:false}",
            "    set content of draft to \(content)",
            "    tell draft",
            "        make new to recipient at end of to recipients with properties {address:\(quoted(message.to))}",
        ]
        if let file {
            script.append("        make new attachment with properties {file name:(POSIX file \(quoted(file.path)))} at after the last paragraph of content")
        }
        script += [
            "    end tell",
            // Mail needs a moment to take the attachment in before sending.
            "    delay 1",
            "    send draft",
            "end tell",
        ]
        return script.joined(separator: "\n")
    }
    #endif
}
