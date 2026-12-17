import Foundation

/// The text of a window, read for the chat at the user's request: the
/// selection, a page's text, a document or code. It goes into one prompt and is
/// never stored; the chip shows what was read and × removes it.
struct WindowText: Equatable, Sendable {

    enum Kind: String, Sendable {
        case selection, page, document, code

        /// How the chip names it.
        var label: String {
            switch self {
            case .selection: "selection"
            case .page:      "page text"
            case .document:  "document"
            case .code:      "code"
            }
        }
    }

    var appName: String
    var bundleId: String?
    var kind: Kind
    var text: String
    /// Part of it was left out: too long for the model.
    var cut = false

    var words: Int { text.split(whereSeparator: \.isWhitespace).count }

    /// "Safari · page text · 1,240 words". The count is grouped the en_US way
    /// whatever the Mac's locale, as every string Luna shows is English.
    var label: String {
        let count = words.formatted(.number.locale(Locale(identifier: "en_US")))
        return "\(appName) · \(kind.label) · \(count) \(words == 1 ? "word" : "words")"
    }
}
