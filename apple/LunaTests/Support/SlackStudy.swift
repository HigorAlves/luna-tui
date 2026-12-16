import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Slack study's inbox, as items the machine has already sorted: Mika's P0 in #incidents 12 m past its
/// reply time, João's P1 DM 4 m over, Ana's P2 due in 41 m, Rafa's thread waiting on others since you replied
/// 2 h ago, and six app posts settled. Each item carries the machine's split and clock.
enum SlackStudy {
    static let incidents = SlackChannel(id: "C1", name: "incidents", kind: .channel)
    static let feedback = SlackChannel(id: "C2", name: "luna-feedback", kind: .channel)
    static let releases = SlackChannel(id: "C3", name: "releases", kind: .channel)
    static let deploys = SlackChannel(id: "C4", name: "deploys", kind: .channel)
    static let mika = SlackAuthor(id: "UMIKA", name: "Mika Kato", isBot: false)
    static let joao = SlackAuthor(id: "UJOAO", name: "João Rocha", isBot: false)
    static let ana = SlackAuthor(id: "UANA", name: "Ana Nunes", isBot: false)
    static let rafa = SlackAuthor(id: "URAFA", name: "Rafa Souza", isBot: false)
    static let tomas = SlackAuthor(id: "UTOMAS", name: "Tomás Lima", isBot: false)
    static let github = SlackAuthor(id: "BGH", name: "GitHub", isBot: true)

    static func ts(_ now: Date, minutesAgo m: Double) -> String { SlackTs.ts(now.addingTimeInterval(-m * 60)) }

    /// The reply clocks the study uses, in minutes, by priority.
    private static let clocks: [ChatPriority: Double] = [.p0: 10, .p1: 30, .p2: 60, .p3: 60]

    static func item(_ now: Date, _ channel: SlackChannel, _ author: SlackAuthor, _ text: String, minutesAgo: Double,
                     _ p: ChatPriority?, expects: Bool = true, why: String = "", category: ChatCategory = .question,
                     by: ChatTriageSource = .rules, thread: Bool = false, replied: Bool = false, draft: String? = nil) -> SlackItem {
        let ts = ts(now, minutesAgo: minutesAgo)
        var i = SlackItem(id: "T1:\(channel.id):\(ts)", kind: channel.isDirect ? .dm : author.isBot ? .automated : .mention, channel: channel,
                          author: author, text: text, ts: ts, threadTs: thread ? ts : nil, matched: channel.isDirect ? ["dm"] : ["me"],
                          permalink: "https://acme.slack.com/archives/\(channel.id)/p\(ts.replacingOccurrences(of: ".", with: ""))",
                          arrivedAt: now.addingTimeInterval(-minutesAgo * 60))
        if let p { i.triage = ChatTriage(priority: p, category: category, expectsReply: expects, summary: "", why: why, by: by, draft: draft) }
        i.youReplied = replied
        let at = now.addingTimeInterval(-minutesAgo * 60)
        if replied {
            i.machine.split = .waitingOnOthers
        } else if expects, let p {
            i.machine.split = .needsReply
            i.machine.due = at.addingTimeInterval((clocks[p] ?? 60) * 60)
        } else {
            i.machine.split = .fyi
        }
        return i
    }

    static func items(_ now: Date) -> [SlackItem] {
        var mika = item(now, incidents, mika, "@higor beta.14 crashes on wake for two of us, can you look?", minutesAgo: 22, .p0,
                        why: "the word \"crashes\" is on your always-P0 list · Mika is a VIP", thread: true)
        mika.count = 2
        mika.replies = 2
        mika.context = [SlackMessage(ts: ts(now, minutesAgo: 40), author: tomas, text: "Same here, MacBook Air M4.")]
        let dm = SlackChannel(id: "D1", name: "João Rocha", kind: .dm)
        var rows = [
            mika,
            item(now, dm, joao, "Can you review luna-tui #87 today?", minutesAgo: 34, .p1, why: "a DM from João · João is a VIP"),
            item(now, feedback, ana, "Idea: the buddy could react to merged PRs", minutesAgo: 19, .p2, why: "Ana mentioned you"),
            item(now, releases, rafa, "I'll send the DMG notarization logs tonight", minutesAgo: 150, .p2, why: "Rafa mentioned you",
                 thread: true, replied: true),
        ]
        for n in 0..<6 {
            rows.append(item(now, deploys, github, "Deploy \(n) of site finished on production", minutesAgo: Double(30 + n), .p3, expects: false,
                             why: "posted by an app", category: .automated))
        }
        return rows
    }

    static func sections(_ now: Date) -> SlackItems.Sections {
        SlackItems.sections(items(now), now: now)
    }
}
