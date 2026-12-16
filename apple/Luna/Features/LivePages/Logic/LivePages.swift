import Foundation

/// Live pages (Labs: Session tools, GxLivePage pin 47), pure: an agent's
/// `page_show {title, options:[{name, html, recommended?}]}` read and
/// refused; where the pages are kept (Application Support/Luna/pages/
/// <session>/, never the project); what the web view may load (a content
/// rule list blocking every load but the page's own, a policy in the
/// document); the one navigation it allows (the first load); and what a pick
/// does: from Luna's own Pick button, "I picked <name>" to the session; from
/// the page's script, at most a highlight.
enum LivePages {
    struct Option: Equatable, Sendable {
        let name: String
        let html: String
        let recommended: Bool
    }

    struct Parsed: Equatable, Sendable {
        let title: String
        let options: [Option]
    }

    /// A page as kept: its options' files beside it, never their words in the index.
    struct Page: Codable, Equatable, Identifiable, Sendable {
        struct Choice: Codable, Equatable, Sendable {
            let name: String
            let file: String
            let recommended: Bool
        }
        let id: UUID
        let session: UUID
        let title: String
        let options: [Choice]
        let created: Date
        var picked: String? = nil
    }

    struct Refusal: Error, Equatable {
        let words: String
        init(_ words: String) { self.words = words }
    }

    nonisolated static let optionLimit = 4
    nonisolated static let htmlLimit = 512 << 10
    nonisolated static let nameLimit = 40
    nonisolated static let titleLimit = 120
    /// Pages a session keeps; the oldest go past it.
    nonisolated static let pagesLimit = 20

    nonisolated static var tools: [[String: Any]] { [
        ["name": "page_show",
         "description": "Show the user options as a Live page in Luna: each option a small self-contained HTML page drawn as the real "
            + "screen, side by side, with your recommendation marked. The pages have no network and no file access: inline your CSS, "
            + "scripts and images (data: URLs). The user's pick comes back as a message, \"I picked <name>\"; don't wait for it. "
            + "A button may call webkit.messageHandlers.pick.postMessage(name) to point at an option; only the user's click picks.",
         "inputSchema": ["type": "object", "required": ["title", "options"], "properties": [
            "title": ["type": "string", "description": "What is being decided, in a few words."],
            "options": ["type": "array", "maxItems": optionLimit, "items": ["type": "object", "required": ["name", "html"], "properties": [
                "name": ["type": "string", "description": "\"A · Fade\"."],
                "html": ["type": "string", "description": "The whole page, self-contained."],
                "recommended": ["type": "boolean"]]]]]]],
    ] }

    /// The tool's input, refused in words the agent can act on.
    nonisolated static func parse(_ json: String) -> Result<Parsed, Refusal> {
        guard let args = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else {
            return .failure(Refusal("page_show needs {title, options:[{name, html, recommended?}]}."))
        }
        let title = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .failure(Refusal("A Live page needs a title: what is being decided.")) }
        let raw = args["options"] as? [[String: Any]] ?? []
        guard (1...optionLimit).contains(raw.count) else { return .failure(Refusal("A Live page has 1 to \(optionLimit) options.")) }
        var options: [Option] = []
        for o in raw {
            let name = (o["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let html = o["html"] as? String ?? ""
            guard !name.isEmpty, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(Refusal("Each option needs a name and its html."))
            }
            guard html.utf8.count <= htmlLimit else { return .failure(Refusal("An option's html is \(htmlLimit >> 10) KB at most.")) }
            guard !options.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                return .failure(Refusal("Two options are named \(name)."))
            }
            options.append(Option(name: String(name.prefix(nameLimit)), html: html, recommended: o["recommended"] as? Bool ?? false))
        }
        return .success(Parsed(title: String(title.prefix(titleLimit)), options: options))
    }

    /// Application Support/Luna/pages.
    nonisolated static func root(appSupport: URL) -> URL {
        appSupport.appendingPathComponent("Luna", isDirectory: true).appendingPathComponent("pages", isDirectory: true)
    }

    nonisolated static func folder(root: URL, session: UUID) -> URL {
        root.appendingPathComponent(session.uuidString, isDirectory: true)
    }

    /// Whether a file is under the pages' root: nothing else is read for a page.
    nonisolated static func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(base + "/")
    }

    /// The policy each document carries: its own inline script and style, and data or blob pictures; nothing fetched.
    nonisolated static let policy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; "
        + "font-src data:; media-src data: blob:; connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; "
        + "object-src 'none'; form-action 'none'; base-uri 'none'"

    /// The option's html with the policy first, after its doctype when it has one.
    nonisolated static func document(_ html: String) -> String {
        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
        let trimmed = html.drop { $0.isWhitespace }
        if trimmed.lowercased().hasPrefix("<!doctype"), let end = trimmed.firstIndex(of: ">") {
            return String(trimmed[...end]) + meta + String(trimmed[trimmed.index(after: end)...])
        }
        return meta + html
    }

    /// WebKit's content rules: block every load, then let only the page's own
    /// kinds through (about:, data:, blob:). http, https, ws, wss, file and
    /// anything else are blocked.
    nonisolated static var contentRules: String {
        let rules: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
            ["trigger": ["url-filter": "^about:"], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^data:"], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^blob:"], "action": ["type": "ignore-previous-rules"]],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The one navigation a page gets: its first load, `loadHTMLString` with
    /// no base (about:blank), in the main frame. A link, a reload, a form, a
    /// frame of its own: refused.
    nonisolated static func allowsNavigation(to url: URL?, initialDone: Bool, mainFrame: Bool) -> Bool {
        guard !initialDone, mainFrame else { return false }
        guard let url else { return true }
        return url.absoluteString == "about:blank"
    }

    enum PickEffect: Equatable, Sendable {
        case nothing
        /// The page's script pointed at an option: it is shown, nothing is sent.
        case highlight(String)
        /// Luna's own Pick button: the message to the session.
        case send(String)
    }

    /// What a pick does: only Luna's own button sends; the page's script may only point.
    nonisolated static func pick(_ name: String, fromButton: Bool, options: [String]) -> PickEffect {
        guard options.contains(name) else { return .nothing }
        return fromButton ? .send(message(name)) : .highlight(name)
    }

    nonisolated static func message(_ name: String) -> String { "I picked \(name)" }

    nonisolated static func reply(_ count: Int) -> String {
        "Shown to the user as a Live page with \(count) option\(count == 1 ? "" : "s"). If they pick one, it comes as a message: "
            + "\"I picked <name>\". Carry on, or end your turn."
    }
}
