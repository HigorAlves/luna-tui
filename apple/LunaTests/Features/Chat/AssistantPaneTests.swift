import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Settings → Assistant's words: what each engine means, and Ask Luna's key —
/// whose it already is, or that macOS or another app has it.
struct AssistantPaneTests {

    private let undo = KeyboardShortcut(keyCode: 6, modifiers: [.control, .option])

    @Test func aKeySnappingHasIsRefusedByName() {
        #expect(AssistantPane.conflict(owner: "Snapping's Undo", status: .bound, shortcut: undo)
                == "Snapping's Undo already uses ⌃⌥Z. Pick another.")
    }

    @Test func aKeyTheSystemHasSaysSo() {
        #expect(AssistantPane.conflict(owner: nil, status: .taken, shortcut: undo) == "macOS or another app has this shortcut.")
    }

    @Test func aFreeKeyHasNoConflict() {
        #expect(AssistantPane.conflict(owner: nil, status: .bound, shortcut: undo) == nil)
        #expect(AssistantPane.conflict(owner: nil, status: .off, shortcut: undo) == nil)
    }

    /// A snapping command or layout is named as Snapping's; the island's and
    /// Writing's keys by their own names; Ask Luna's own is never its rival.
    @Test func whoHasTheKey() {
        let commands = SnapCommand.defaults
        #expect(AssistantPane.askOwner(of: undo, commands: commands, layouts: [], others: []) == "Snapping's Undo")
        let space = KeyboardShortcut(keyCode: 49, modifiers: [.control, .option])
        let others = [NamedShortcut(name: "Writing's Speak", shortcut: space),
                      NamedShortcut(name: "Ask Luna", shortcut: ActionSettings().askShortcut)]
        #expect(AssistantPane.askOwner(of: space, commands: commands, layouts: [], others: others) == "Writing's Speak")
        #expect(AssistantPane.askOwner(of: ActionSettings().askShortcut, commands: commands, layouts: [], others: others) == nil)
    }

    /// Each of the three recorders (Ask Luna, Open Chat, Talk to Chat)
    /// refuses the others' keys, by name, and never its own.
    @Test func eachChatKeyRecorderRefusesTheOthersButNeverItself() {
        let commands = SnapCommand.defaults, a = ActionSettings()
        let others = SnapService.otherShortcuts(island: nil, writing: WritingSettings(), actions: a)
        for key in ActionSettings.Key.allCases {
            #expect(AssistantPane.owner(of: a[keyPath: key.shortcut], excluding: key.name, commands: commands,
                                        layouts: [], others: others) == nil, "\(key.name) never refuses its own")
        }
        #expect(AssistantPane.owner(of: a.askShortcut, excluding: "Open Chat", commands: commands, layouts: [], others: others)
                == "Ask Luna")
        #expect(AssistantPane.owner(of: a.chatShortcut, excluding: "Talk to Chat", commands: commands, layouts: [], others: others)
                == "Open Chat")
        #expect(AssistantPane.owner(of: a.talkShortcut, excluding: "Ask Luna", commands: commands, layouts: [], others: others)
                == "Talk to Chat")
        #expect(AssistantPane.owner(of: undo, excluding: "Talk to Chat", commands: commands, layouts: [], others: others)
                == "Snapping's Undo")
        #expect(ActionSettings.Key.allCases.map(\.name) == ["Ask Luna", "Open Chat", "Talk to Chat"])
    }

    /// What each chat key does, and that Talk sends nothing.
    @Test func theChatKeysFootnotesSayWhatTheyDo() {
        let a = ActionSettings()
        #expect(AssistantPane.chatFootnote(shortcut: a.chatShortcut) == "Press ⌃⌥O to open Chat, ready to type.")
        let talk = AssistantPane.talkFootnote(shortcut: a.talkShortcut, ask: a.askShortcut)
        #expect(talk.hasPrefix("Hold ⌃⌥V and talk: your words are typed into Chat's field."))
        #expect(talk.contains("Nothing is sent until you press ↩."))
        #expect(talk.contains("While Chat shows, ⌃⌥A does the same."))
    }

    @Test func theFootnoteNamesTheKeyAndTheBuild() {
        let line = AssistantPane.askFootnote(shortcut: ActionSettings().askShortcut)
        #expect(line.hasPrefix("Hold ⌃⌥A and say what you want: “put Safari on the left”, “arrange my windows”, “focus for 50 minutes”."))
        #expect(line.contains("Nothing moves until you press Move them."))
        #if APPSTORE
        #expect(line.hasSuffix("Moving windows needs Luna's direct build."))
        #else
        #expect(!line.contains("direct build"))
        #endif
        #expect(AssistantPane.privacyFootnote.hasPrefix("Luna reads the window in front only when you ask"))
    }

    @Test func theEngineSummariesNameWhoAnswers() {
        #expect(AssistantPane.summary(of: .auto) == "Apple Intelligence answers, on this Mac or in Apple's Private Cloud. Claude or Codex answers only when Apple Intelligence can't, or when you ask it to.")
        #expect(AssistantPane.summary(of: .onDevice) == "Every message stays on this Mac. Nothing is sent anywhere.")
        #expect(AssistantPane.summary(of: .claude) == "Every message goes to Claude, on your API key or your Claude subscription, with web search.")
        #expect(AssistantPane.summary(of: .codex) == "Every message goes to Codex, on your OpenAI API key or your ChatGPT subscription.")
    }

    /// A subscription says whether its CLI is signed in, and how to sign in when not.
    @Test func eachProviderSaysHowItIsPaidFor() {
        #expect(AssistantPane.signInLine(.signedIn(plan: "Claude Max"), .claude) == "Signed in · Claude Max")
        #expect(AssistantPane.signInLine(.signedOut, .codex) == "Not signed in · run `codex login` in Terminal")
        #expect(AssistantPane.signInLine(.notInstalled, .claude) == "Not installed")
        for provider in AssistantProvider.allCases {
            for access in AssistantAccess.allCases {
                #expect(AssistantPane.footnote(provider, access: access).contains("Ask \(provider.displayName)"))
            }
        }
        #expect(AssistantPane.footnote(.codex, access: .apiKey).contains("nothing is stored on OpenAI's side"))
        #if APPSTORE
        #expect(AssistantPane.access(.subscription) == .apiKey, "no CLI in the sandbox")
        #else
        #expect(AssistantPane.access(.subscription) == .subscription)
        #endif
    }
}
