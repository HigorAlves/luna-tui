import Foundation

/// Reads a captured line the way Ellie's Quick Capture does, all on the Mac:
/// `#label`, `@project`, `=45m`, `!high` (or `!1`–`!4`, the priority keys) and a date or time in words
/// ("tomorrow at 10am", "Friday"), each lifted out of the title.
///
///     Send the proposal tomorrow at 10am #Work @luna-notch =45m
///
/// Labels and projects match the board's own names first, so `#Deep work`
/// finds "Deep work"; an unknown `#word` is a new label, an unknown `@word`
/// stays in the title (no project is made from it).
enum CaptureParser {
    struct Parsed: Equatable, Sendable {
        var title: String
        var labels: [String] = []
        var project: String? = nil
        var estimateMinutes: Int? = nil
        var day: String? = nil
        var startMinute: Int? = nil
        var priority: BoardPriority? = nil
        /// What was understood, where, for tinting the field: ranges in the original text.
        var tokens: [Token] = []
    }

    struct Token: Equatable, Sendable {
        enum Kind: String, Sendable { case label, project, estimate, date, priority }
        var kind: Kind
        var range: Range<Int>
        var text: String
    }

    nonisolated static func parse(_ text: String, labels known: [String] = [], projects: [String] = [],
                                  now: Date = Date(), calendar: Calendar = .current) -> Parsed {
        var out = Parsed(title: text)
        var cut: [Range<String.Index>] = []
        let s = text

        // #label and @project: the longest known name that follows, else one word.
        func names(after sigil: Character, known: [String], kind: Token.Kind, onlyKnown: Bool = false) -> [(String, Range<String.Index>)] {
            var found: [(String, Range<String.Index>)] = []
            var i = s.startIndex
            while i < s.endIndex {
                if s[i] == sigil, i == s.startIndex || s[s.index(before: i)].isWhitespace {
                    let start = s.index(after: i)
                    let rest = s[start...]
                    let match = known.sorted { $0.count > $1.count }.first { name in
                        rest.lowercased().hasPrefix(name.lowercased())
                            && (rest.count == name.count || !(rest[rest.index(rest.startIndex, offsetBy: name.count)].isLetter
                                                                || rest[rest.index(rest.startIndex, offsetBy: name.count)].isNumber))
                    }
                    let end: String.Index
                    let name: String
                    if let match {
                        end = s.index(start, offsetBy: match.count)
                        name = match
                    } else if onlyKnown {
                        i = s.index(after: i)
                        continue
                    } else {
                        end = rest.firstIndex { $0.isWhitespace } ?? s.endIndex
                        name = String(s[start..<end])
                    }
                    if !name.isEmpty { found.append((name, i..<end)) }
                    i = end
                } else {
                    i = s.index(after: i)
                }
            }
            return found
        }

        for (name, r) in names(after: "#", known: known, kind: .label) {
            if !out.labels.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { out.labels.append(name) }
            cut.append(r); out.tokens.append(token(.label, r, in: s))
        }
        if let (name, r) = names(after: "@", known: projects, kind: .project, onlyKnown: true).first {
            out.project = name
            cut.append(r); out.tokens.append(token(.project, r, in: s))
        }

        // =45m, =1h30m, =1.5h, =90
        if let m = s.range(of: #"(?<=^|\s)=(\d+(?:\.\d+)?)(h|m)?(?:(\d+)m)?(?=\s|$)"#, options: .regularExpression) {
            let raw = String(s[m].dropFirst())
            out.estimateMinutes = minutes(raw)
            cut.append(m); out.tokens.append(token(.estimate, m, in: s))
        }

        // !urgent, !high, !medium, !low, or the priority keys !1 to !4
        if let m = s.range(of: #"(?<=^|\s)!(urgent|high|medium|low|[1-4])(?=\s|$)"#, options: [.regularExpression, .caseInsensitive]) {
            let word = String(s[m].dropFirst()).lowercased()
            out.priority = switch word {
            case "1": .urgent
            case "2": .high
            case "3": .medium
            case "4": .low
            default: BoardPriority(rawValue: word)
            }
            cut.append(m); out.tokens.append(token(.priority, m, in: s))
        }

        // A date or time in words, outside what was already taken.
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
            let ns = s as NSString
            for match in detector.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                guard let r = Range(match.range, in: s), let detected = match.date,
                      !cut.contains(where: { $0.overlaps(r) }) else { continue }
                let phrase = s[r]
                let date = Self.anchored(detected, phrase: String(phrase), now: now, calendar: calendar)
                // "at 10am" reads better cut with its "at"; a leading "on" or "by" too.
                var start = r.lowerBound
                for word in ["at ", "on ", "by "] {
                    if let w = s.range(of: word, options: [.backwards, .caseInsensitive], range: s.startIndex..<r.lowerBound),
                       w.upperBound == r.lowerBound, w.lowerBound == s.startIndex || s[s.index(before: w.lowerBound)].isWhitespace {
                        start = w.lowerBound
                    }
                }
                let whole = start..<r.upperBound
                out.day = BoardLogic.dayKey(date, calendar: calendar)
                if hasTime(String(phrase)) {
                    let c = calendar.dateComponents([.hour, .minute], from: date)
                    out.startMinute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                }
                cut.append(whole); out.tokens.append(token(.date, whole, in: s))
                break
            }
        }

        var title = s
        for r in cut.sorted(by: { $0.lowerBound > $1.lowerBound }) { title.removeSubrange(r) }
        out.title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        out.tokens.sort { $0.range.lowerBound < $1.range.lowerBound }
        return out
    }

    /// The detector reads relative words against the real clock and takes no
    /// reference date: a weekday is moved to the next one after `now`,
    /// today/tomorrow/tonight by the same number of days; an absolute date
    /// stays. The time of day is kept.
    nonisolated static func anchored(_ date: Date, phrase: String, now: Date, calendar: Calendar, clock: Date = Date()) -> Date {
        let lower = phrase.lowercased()
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        func at(_ day: Date) -> Date { calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: day) ?? day }
        let weekdays = calendar.weekdaySymbols.map { $0.lowercased() }
        if let index = weekdays.firstIndex(where: { lower.contains($0) || lower.contains(String($0.prefix(3)) + " ") || lower.hasSuffix(String($0.prefix(3))) }) {
            var next = calendar.startOfDay(for: now)
            repeat { next = calendar.date(byAdding: .day, value: 1, to: next) ?? next } while calendar.component(.weekday, from: next) != index + 1
            return at(next)
        }
        guard ["today", "tonight", "tomorrow", "yesterday"].contains(where: { lower.contains($0) }) else { return date }
        let shift = calendar.dateComponents([.day], from: calendar.startOfDay(for: clock), to: calendar.startOfDay(for: date)).day ?? 0
        return at(calendar.date(byAdding: .day, value: shift, to: calendar.startOfDay(for: now)) ?? now)
    }

    /// "45m" 45, "1h30m" 90, "1.5h" 90, "2h" 120, "90" 90.
    nonisolated static func minutes(_ raw: String) -> Int? {
        let lower = raw.lowercased()
        if let h = lower.range(of: "h") {
            let hours = Double(lower[..<h.lowerBound]) ?? 0
            let rest = lower[h.upperBound...].replacingOccurrences(of: "m", with: "")
            return Int((hours * 60).rounded()) + (Int(rest) ?? 0)
        }
        return Int(lower.replacingOccurrences(of: "m", with: ""))
    }

    /// Whether the words name a time of day, not only a day.
    nonisolated static func hasTime(_ phrase: String) -> Bool {
        phrase.range(of: #"\b\d{1,2}(:\d{2})?\s?(am|pm)\b|\b\d{1,2}:\d{2}\b|\bnoon\b|\bmidnight\b|\bh\d{2}\b"#,
                     options: [.regularExpression, .caseInsensitive]) != nil
    }

    private nonisolated static func token(_ kind: Token.Kind, _ r: Range<String.Index>, in s: String) -> Token {
        Token(kind: kind, range: s.distance(from: s.startIndex, to: r.lowerBound)..<s.distance(from: s.startIndex, to: r.upperBound),
              text: String(s[r]))
    }
}
