import Foundation
import LunaMachine

/// Which lines of a patch a review comment sits on: the changed line and a few lines round it, from the one hunk it is in.
enum ReviewHunk {
    struct Window: Equatable {
        let lines: [DiffLine]
        /// The commented line's place in `lines`.
        let target: Int
    }

    /// `side` "LEFT" counts the old file's lines, anything else the new file's. Nil when the patch has no such line.
    nonisolated static func window(patch: String, line: Int, side: String?, context: Int = 3) -> Window? {
        var hunks: [[(line: DiffLine, old: Int?, new: Int?)]] = []
        var old = 0, new = 0
        for raw in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.hasPrefix("@@") {
                let numbers = raw.split(separator: " ").dropFirst().prefix(2).map { $0.dropFirst().split(separator: ",").first.flatMap { Int($0) } ?? 0 }
                guard numbers.count == 2 else { continue }
                (old, new) = (numbers[0], numbers[1])
                hunks.append([])
            } else if !hunks.isEmpty, !raw.hasPrefix("\\") {
                let text = String(raw.dropFirst())
                switch raw.first {
                case "+": hunks[hunks.count - 1].append((DiffLine(mark: .added, text: text), nil, new)); new += 1
                case "-": hunks[hunks.count - 1].append((DiffLine(mark: .removed, text: text), old, nil)); old += 1
                case " ": hunks[hunks.count - 1].append((DiffLine(mark: .same, text: text), old, new)); old += 1; new += 1
                default: break
                }
            }
        }
        for hunk in hunks {
            guard let at = hunk.firstIndex(where: { (side == "LEFT" ? $0.old : $0.new) == line }) else { continue }
            let from = max(0, at - context), to = min(hunk.count - 1, at + context)
            return Window(lines: hunk[from...to].map(\.line), target: at - from)
        }
        return nil
    }
}

/// The words of a review a gate would post: the verdict, the counts, what a confirm sheet says of it, and the gate's own button.
enum ReviewWords {
    nonisolated static func verdict(_ event: ReviewDraft.Event) -> String {
        switch event {
        case .approve: "Approve"
        case .requestChanges: "Request changes"
        case .comment: "Comment"
        case .unknown: "Verdict can't be read"
        }
    }

    /// "3 line comments · 1 thread reply".
    nonisolated static func counts(_ review: ReviewDraft) -> String {
        let n = review.comments.count
        let comments = n == 0 ? "No line comments" : n == 1 ? "1 line comment" : "\(n) line comments"
        let r = review.threadReplies.count
        return r == 0 ? comments : comments + " · " + (r == 1 ? "1 thread reply" : "\(r) thread replies")
    }

    /// How many line comments each file has.
    nonisolated static func findings(_ review: ReviewDraft) -> [String: Int] {
        review.comments.reduce(into: [:]) { $0[$1.path, default: 0] += 1 }
    }

    /// Longer than the three lines the block shows before Read all.
    nonisolated static func isLong(_ body: String) -> Bool {
        body.split(separator: "\n", omittingEmptySubsequences: false).count > 3 || body.count > 280
    }

    /// The primary verb of a ticket's gate and what it does. A review gate posts a review; it ships nothing.
    nonisolated static func approval(_ ticket: MachineTicket?) -> (verb: String, text: String) {
        if let ticket, TicketWords.postsReview(ticket) { return ("Post review…", "The review is posted on the pull request, as shown here with what you changed.") }
        let ship = ticket?.state == "awaiting_ship"
        return (ship ? "Ship…" : "Approve…", ship ? "The pull request is merged, and the ticket is done." : "The ticket moves on to Build with the plan as written.")
    }

    /// A gate button's title: the ship key's is "Post review…" where the gate posts a review.
    nonisolated static func gateTitle(_ title: String, ships: Bool, ticket: MachineTicket?) -> String {
        ships && ticket.map(TicketWords.postsReview) == true ? approval(ticket).verb : title
    }

    /// What the confirm sheet shows: the review as it would be posted, whole, and that you changed it.
    nonisolated static func confirmFacts(_ edit: ReviewEdit) -> [KeyPrompt.Fact] {
        let review = edit.review
        var facts: [KeyPrompt.Fact] = [.init(label: "Verdict", value: verdict(review.event)), .init(label: "With it", value: counts(review))]
        if edit.isEdited { facts.append(.init(label: "Edited", value: "By you: " + changed(edit))) }
        if !review.body.isEmpty { facts.append(.init(label: "Body", value: review.body)) }
        for c in review.comments { facts.append(.init(label: "\(c.path):\(c.line)" + (c.side == "LEFT" ? " (old)" : ""), value: c.body)) }
        for r in review.threadReplies { facts.append(.init(label: "Reply " + (r.path ?? r.threadId), value: r.body + (r.resolve ? " (resolves the thread)" : ""))) }
        return facts
    }

    /// "the verdict, the body and 1 removed comment".
    nonisolated static func changed(_ edit: ReviewEdit) -> String {
        let removed = edit.draft.comments.indices.filter { edit.isRemoved(commentAt: $0) }.count
        let reworded = edit.draft.comments.indices.filter { edit.isEdited(commentAt: $0) && !edit.isRemoved(commentAt: $0) }.count
        let parts = [edit.isEventEdited ? "the verdict" : nil, edit.isBodyEdited ? "the body" : nil,
                     reworded > 0 ? "\(reworded) reworded comment\(reworded == 1 ? "" : "s")" : nil,
                     removed > 0 ? "\(removed) removed comment\(removed == 1 ? "" : "s")" : nil].compactMap { $0 }
        return parts.dropLast().joined(separator: ", ") + (parts.count > 1 ? " and " : "") + (parts.last ?? "")
    }
}
