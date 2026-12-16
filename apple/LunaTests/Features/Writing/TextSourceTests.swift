import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// What the card works on: the selection, a selection Luna copies itself when
/// Accessibility can't read it, else the clipboard — never a password field
/// or an app on the never-read list. A borrowed clipboard is given back whole.
@MainActor
struct TextSourceTests {

    private func decide(trusted: Bool = true, neverRead: Bool = false, secure: Bool = false,
                        selection: String?, clipboard: String?) -> TextSource.Step {
        TextSource.decide(axTrusted: trusted, neverRead: neverRead, secureField: secure,
                          selection: selection, clipboard: clipboard)
    }

    @Test func refusals() {
        #expect(decide(neverRead: true, selection: "x", clipboard: "y") == .refused(.neverRead))
        #expect(decide(secure: true, selection: "x", clipboard: "y") == .refused(.secureField))
        #expect(decide(selection: String(repeating: "a", count: 20_001), clipboard: nil) == .refused(.tooLong))
        #expect(decide(trusted: false, selection: nil, clipboard: String(repeating: "a", count: 20_001)) == .refused(.tooLong))
    }

    @Test func theSelectionComesFirst() {
        #expect(decide(selection: "hi", clipboard: "y") == .useSelection)
    }

    @Test func anUnreadableSelectionIsCopied() {
        #expect(decide(selection: nil, clipboard: "y") == .copySelection)
    }

    @Test func nothingSelectedReadsTheClipboard() {
        #expect(decide(selection: "", clipboard: "y") == .useClipboard)
        #expect(decide(selection: "  \n", clipboard: "y") == .useClipboard)
    }

    @Test func theAppStoreBuildReadsTheClipboard() {
        #expect(decide(trusted: false, selection: nil, clipboard: "y") == .useClipboard)
        #expect(decide(trusted: false, selection: nil, clipboard: " ") == .nothing)
        #expect(decide(trusted: false, selection: nil, clipboard: nil) == .nothing)
    }

    @Test func aBorrowedClipboardIsGivenBackWhole() {
        let board = NSPasteboard(name: NSPasteboard.Name("LunaTests-\(UUID())"))
        defer { board.releaseGlobally() }
        let raw = NSPasteboard.PasteboardType("dev.higoralves.test.raw")
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString("mine", forType: .string)
        item.setData(Data([1, 2, 3]), forType: raw)
        board.writeObjects([item])

        let saved = ClipboardGuard.snapshot(board)
        board.clearContents()
        board.setString("theirs", forType: .string)
        ClipboardGuard.restore(saved, to: board)

        #expect(board.string(forType: .string) == "mine")
        #expect(board.data(forType: raw) == Data([1, 2, 3]))
    }

    // MARK: - A clipboard that isn't Luna's to read

    @Test func concealedOrTransientClipboardIsPrivate() {
        let never = WritingSettings.defaultNeverRead
        #expect(ClipboardGuard.isPrivate(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], source: nil, neverRead: never))
        #expect(ClipboardGuard.isPrivate(types: ["public.utf8-plain-text", "org.nspasteboard.TransientType"], source: nil, neverRead: never))
        #expect(ClipboardGuard.isPrivate(types: ["public.utf8-plain-text"], source: "com.1password.1password", neverRead: never))
        #expect(!ClipboardGuard.isPrivate(types: ["public.utf8-plain-text"], source: "com.apple.Notes", neverRead: never))
        #expect(!ClipboardGuard.isPrivate(types: ["public.utf8-plain-text"], source: nil, neverRead: never))
    }

    @Test func aPrivateClipboardIsNeverRead() {
        let board = NSPasteboard(name: NSPasteboard.Name("LunaTests-\(UUID())"))
        defer { board.releaseGlobally() }
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString("hunter2", forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        board.writeObjects([item])
        #expect(ClipboardGuard.readableText(board, neverRead: []) == nil)
        board.clearContents()
        board.setString("hello there", forType: .string)
        #expect(ClipboardGuard.readableText(board, neverRead: []) == "hello there")
    }

    @Test func passwordManagersAreNeverRead() {
        for id in ["org.keepassxc.keepassxc", "com.hicknhacksoftware.MacPass", "me.proton.pass.electron",
                   "com.markmcguill.strongbox.mac", "com.lastpass.LastPass"] {
            #expect(WritingSettings.defaultNeverRead.contains(id))
        }
    }

    @Test func aBorrowedWriteIsMarkedTransient() {
        let board = NSPasteboard(name: NSPasteboard.Name("LunaTests-\(UUID())"))
        defer { board.releaseGlobally() }
        ClipboardGuard.writeTransient("the fix", to: board)
        #expect(board.string(forType: .string) == "the fix")
        #expect(board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) == true)
        #expect(board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")) == true)
    }
}
