# Features/Chat

The notch's assistant: router, service, engines (Apple, Claude, Codex), context reading, the chat's two tools, the Chat tab and Assistant Settings.

## Files

### Island/
- `PromptView.swift` — the Chat tab: .prompt fresh at 248, .conversation at 320, one mounted view

### Live/
- `AppleChatEngine.swift` — FoundationModels, on device or Private Cloud
- `AssistantAccess.swift`
- `AssistantRouter.swift` — which engine
- `AssistantService.swift` — a turn, streamed
- `AssistantSignIn.swift`
- `BuddyReply.swift`
- `CLIChat.swift`
- `ChatDeck.swift` — the Chat tab at work: its keys, the engine menu, tickets shown first and kept on Keep, Ask a session; its suggestions kept in a TrackedValue, worked out again only when what they read changes
- `ChatEngine.swift`
- `ChatTools.swift` — readWindow, lunaStatus, Deixis — "this", "here"
- `ClaudeChatEngine.swift`
- `ClaudeService.swift`
- `ContextBudget.swift` — cut to the model's context
- `LunaStatus.swift`
- `OpenAIService.swift`
- `TextTreeWalker.swift` — never a password field
- `WindowContextCapture.swift` — + PromptTarget: the window a chat's context names, by its app and frame
- `WindowReader.swift` — AX, direct build
- `WindowText.swift` — the chip's label

### Logic/
- `NotchChat.swift` — the Chat tab, pure: the "this" chip, suggestions from Luna's state, the engine menu's lines and badges, the footer's words, an answer as the Inbox's rows, tickets from an answer, the DO line, the keys

### Settings/
- `AssistantPane.swift` — Settings → Assistant

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Services/Assistant/         the notch's chat: AssistantRouter (which engine), AssistantService (a turn, streamed), ChatDeck (the Chat
                                tab at work: its keys, the engine menu, tickets shown first and kept on Keep, Ask a session; its suggestions
                                kept in a TrackedValue, worked out again only when what they read changes), ChatEngine +
                                AppleChatEngine (FoundationModels, on device or Private Cloud), ClaudeChatEngine + CodexChatEngine (a key or
                                the CLI's sign-in: ClaudeService, OpenAIService, CLIChat), AssistantAccess + AssistantSignIn, BuddyReply
```

```
    Services/Assistant/Context/ a window's text for the chat, on request: WindowReader (AX, direct build), TextTreeWalker (never a password
                                field), ContextBudget (cut to the model's context), WindowText (the chip's label)
```

```
    Services/Assistant/Tools/   the chat's two tools: ChatTools (readWindow, lunaStatus, Deixis — "this", "here"), LunaStatus
```
