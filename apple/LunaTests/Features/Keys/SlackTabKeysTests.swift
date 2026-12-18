import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The machine's Slack tab and its keys, as a window gives them. Nothing is
/// connected: what a key would send is refused and said.
@MainActor
@Suite(.serialized, .tags(.ui))
struct SlackTabKeysTests {
    private func item(_ id: String, _ split: ChatSplit = .needsReply, priority: ChatPriority = .p1) -> SlackItem {
        var i = SlackItem(id: id, kind: .mention, channel: .init(id: "C1", name: "incidents", kind: .channel), author: .init(id: "U2", name: "Mika Kato", isBot: false),
                          text: "hello \(id)", ts: "1796119200.\(id.count)", threadTs: "1.1", permalink: "https://acme.slack.com/x", arrivedAt: Date(timeIntervalSince1970: 1_796_119_200))
        i.triage = ChatTriage(priority: priority, category: .question, expectsReply: true, summary: "s", why: "", by: .model)
        i.machine = SlackMachineFacts(workspace: "T1", split: split)
        return i
    }

    private func tab(_ body: (KeyWindow, InboxSlackPane, SlackInbox) async -> Void) async {
        let inbox = SlackInbox()
        inbox.preview(state: .connected, items: [item("T1:C1:1"), item("T1:C1:22"), item("T1:C1:333", .waitingOnOthers), item("T1:C1:4444", .done)])
        for id in inbox.items.keys { inbox.previewThreads[id] = [] }
        let pane = InboxSlackPane.shared, was = pane.slack
        pane.slack = inbox
        pane.pick(nil)
        let window = KeyWindow(InboxSlackView(board: Board(), onOpen: { _ in }), width: 1000, height: 600)
        await window.focused()
        await body(window, pane, inbox)
        window.close()
        pane.forgetAll()
        pane.pick(nil)
        pane.slack = was
    }

    @Test func theReplyBoxDoesNotHoldTheCursorWhenTheTabShows() async {
        await tab { window, pane, _ in
            // "Not within a moment": the reply box could take the cursor late, so this wait stays real.
            await window.rest(300)
            #expect(!BoardView.isTyping(window.window))
            #expect(window.window.firstResponder is KeyCatcherView)
            pane.askReplyFocus()
            await window.settle { BoardView.isTyping(window.window) }
            #expect(BoardView.isTyping(window.window))
        }
    }

    @Test func theyWalkTheRowsAndTheGroups() async {
        await tab { window, pane, _ in
            await window.settle { pane.selected != nil }
            let first = pane.selected
            await window.press("j")
            await window.settle { pane.selected != first }
            #expect(pane.selected != first)
            await window.press("g", "g")
            await window.settle { pane.selected == first }
            #expect(pane.selected == first)
            await window.press("2")
            await window.settle { pane.selected == "T1:C1:333" }
            #expect(pane.selected == "T1:C1:333")
            await window.press("6")
            await window.settle { pane.selected == "T1:C1:4444" }
            #expect(pane.selected == "T1:C1:4444" && pane.openGroups == ["done"], "folded, it opens")
        }
    }

    @Test func eachOpensItsOwn() async {
        await tab { window, pane, inbox in
            await window.settle { pane.selected != nil }
            await window.press("W")
            await window.settle { pane.watching }
            #expect(pane.watching)
            pane.watching = false
            await window.focused()
            await window.press("t")
            await window.settle { pane.ticketing != nil }
            #expect(pane.ticketing == pane.selected)
            pane.ticketing = nil
            await window.focused()
            let id = pane.selected!
            await window.press("!")
            await window.settle { inbox.refusals[id] != nil }
            #expect(inbox.refusals[id]?.contains("isn't connected") == true, "asked of the machine, and refused")
        }
    }

    /// r is the box's: its letters are typed, and none of them is a key.
    @Test func whileTypingNoLetterIsAKey() async {
        await tab { window, pane, inbox in
            await window.settle { pane.selected != nil }
            let id = pane.selected!
            // The box hands back a cursor it was not asked for, and it is built again while the pane fills: press r once more.
            for _ in 0..<5 where !BoardView.isTyping(window.window) {
                await window.press("r")
                for _ in 0..<40 where !BoardView.isTyping(window.window) { try? await Task.sleep(for: .milliseconds(10)) }
            }
            await window.settle("(the box has the cursor)") { BoardView.isTyping(window.window) }
            #expect(BoardView.isTyping(window.window))
            await window.type("dtW")
            await window.settle { pane.draft(id) == "dtW" }
            #expect(pane.draft(id) == "dtW" && pane.ticketing == nil && !pane.watching && pane.selected == id, "draft \(pane.draft(id)), ticketing \(String(describing: pane.ticketing)), watching \(pane.watching)")
            await window.press("enter")
            await window.turn()
            #expect(inbox.unsettled.isEmpty && pane.sending == nil, "a bare ↩ sends nothing")
        }
    }
}
