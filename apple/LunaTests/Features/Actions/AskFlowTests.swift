import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

struct AskFlowTests {
    let one = AskOption(id: 1, name: "One in front", detail: "", thumbnail: .style(.oneInFront, count: 3, portrait: false), answer: LunaRequest(style: .oneInFront))
    let two = AskOption(id: 2, name: "Even grid", detail: "", thumbnail: .style(.evenGrid, count: 3, portrait: false), answer: LunaRequest(style: .evenGrid))
    var asking: AskFlow.Phase { .asking(AskQuestion(title: "How?", options: [one, two], request: LunaRequest(intent: .arrange))) }
    let plan = ActionPlan(lines: ["Safari → left half"], done: "1 window, left half.")

    @Test func digitsChoose() {
        #expect(AskFlow.key(18, [], in: asking) == .init(taken: true, action: .choose(one)))
        #expect(AskFlow.key(19, [], in: asking) == .init(taken: true, action: .choose(two)))
        #expect(AskFlow.key(20, [], in: asking) == .init(taken: true, action: nil), "3 has no option here")
        #expect(AskFlow.key(21, [], in: asking) == .init(taken: true, action: nil), "4 has no option here")
        #expect(AskFlow.key(53, [], in: asking) == .init(taken: true, action: .cancel))
        #expect(AskFlow.key(0, [], in: asking).taken == false, "a letter goes on to the panel")
    }

    @Test func returnConfirmsOnlyThePreview() {
        #expect(AskFlow.key(36, [], in: .preview(plan, others: true)).action == .confirm)
        #expect(AskFlow.key(76, [], in: .preview(plan, others: false)).action == .confirm)
        #expect(AskFlow.key(48, [], in: .preview(plan, others: true)).action == .otherWays)
        #expect(AskFlow.key(48, [], in: .preview(plan, others: false)).action == nil)
        #expect(AskFlow.key(53, [], in: .preview(plan, others: false)).action == .cancel)
        #expect(AskFlow.key(36, [], in: asking).action == nil)
        #expect(AskFlow.key(36, [], in: .listening(settled: "", volatile: "")).taken == false)
    }

    @Test func doneOffersUndoAndSave() {
        let done = AskFlow.Phase.done(line: "Done.", undoable: true, canSave: false)
        #expect(AskFlow.key(6, [.control, .option], in: done).action == .undo)
        #expect(AskFlow.key(1, [.command], in: done).action == nil, "nothing to save")
        #expect(AskFlow.key(53, [], in: done).action == .close)
        #expect(AskFlow.key(36, [], in: done).action == .close)

        let saved = AskFlow.Phase.done(line: "Done.", undoable: false, canSave: true)
        #expect(AskFlow.key(1, [.command], in: saved) == .init(taken: true, action: .saveDesk))
        #expect(AskFlow.key(6, [.control, .option], in: saved).action == nil, "nothing to undo")
    }

    @Test func refusedAndFailedClose() {
        let refused = AskFlow.Phase.refused(Refusal(message: "No.", whereToDoIt: "In the notch."))
        let failed = AskFlow.Phase.failed("Luna Actions need Apple Intelligence or Claude.")
        for phase in [refused, failed] {
            #expect(AskFlow.key(53, [], in: phase).action == .close)
            #expect(AskFlow.key(36, [], in: phase).action == .close)
            #expect(AskFlow.key(18, [], in: phase).taken == false)
        }
    }

    @Test func workingPhasesTakeOnlyEscape() {
        let working: [AskFlow.Phase] = [.listening(settled: "put", volatile: "Safari"), .thinking(heard: "x"), .running(plan)]
        for phase in working {
            // A run under way can't be called back: Esc folds nothing while windows still move.
            let esc: AskFlow.Action? = phase == .running(plan) ? nil : .cancel
            #expect(AskFlow.key(53, [], in: phase) == .init(taken: true, action: esc))
            for code: UInt16 in [36, 76, 48, 18, 1, 6, 0] {
                #expect(AskFlow.key(code, [], in: phase).taken == false)
            }
        }
        #expect(AskFlow.key(53, [], in: .idle).taken == false, "idle owns no keys")
    }

    @Test func heights() {
        #expect(AskFlow.height(for: .listening(settled: "", volatile: "")) == .read)
        #expect(AskFlow.height(for: .thinking(heard: "x")) == .read)
        #expect(AskFlow.height(for: asking) == .read)
        #expect(AskFlow.height(for: .preview(plan, others: false)) == .read)
        #expect(AskFlow.height(for: .running(plan)) == .read)
        #expect(AskFlow.height(for: .done(line: "", undoable: false, canSave: false)) == .glance)
        #expect(AskFlow.height(for: .refused(Refusal(message: "", whereToDoIt: ""))) == .glance)
        #expect(AskFlow.height(for: .failed("")) == .glance)
        #expect(AskFlow.height(for: .idle) == nil)
    }

    @Test func whatHoldsTheIslandOpen() {
        #expect(AskFlow.Phase.running(plan).isActive)
        #expect(asking.isActive)
        #expect(!AskFlow.Phase.idle.isActive)
        #expect(!AskFlow.Phase.done(line: "", undoable: false, canSave: false).isActive)
        #expect(RequestPlanner.maxOptions == AskFlow.maxOptions)
    }

    /// ⏎ confirms only a press of its own, once the preview has been seen:
    /// a held ⏎'s repeats, or one landing as the preview appears (the ⏎
    /// that sent a typed request), move nothing.
    @Test func returnConfirmsOnlyAFreshPressOnAPreviewSeen() {
        let preview = AskFlow.Phase.preview(ActionPlan(lines: [], done: ""), others: false)
        #expect(AskFlow.key(36, [], in: preview) == .init(taken: true, action: .confirm))
        #expect(AskFlow.key(36, [], isRepeat: true, in: preview) == .init(taken: true, action: nil))
        #expect(AskFlow.key(36, [], shownFor: AskFlow.armDelay - 0.05, in: preview) == .init(taken: true, action: nil))
        #expect(AskFlow.key(76, [], shownFor: AskFlow.armDelay + 0.05, in: preview) == .init(taken: true, action: .confirm))
        #expect(AskFlow.armDelay == 0.3)
        // Esc is Esc, held or not.
        #expect(AskFlow.key(53, [], isRepeat: true, shownFor: 0, in: preview) == .init(taken: true, action: .cancel))

        // The ⏎ that confirmed, still held, does not close what it led to.
        let done = AskFlow.Phase.done(line: "Done.", undoable: true, canSave: false)
        #expect(AskFlow.key(36, [], isRepeat: true, in: done) == .init(taken: true, action: nil))
        #expect(AskFlow.key(36, [], isRepeat: true, in: .failed("No.")) == .init(taken: true, action: nil))
        #expect(AskFlow.key(36, [], in: done) == .init(taken: true, action: .close))
    }
}
