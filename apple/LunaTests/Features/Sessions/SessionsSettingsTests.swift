import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// Settings → Sessions as values: every read is safe, and unset or stale
/// means what Luna did before the setting existed.
@Suite struct SessionsSettingsTests {
    /// A throwaway store, so no test touches the user's own defaults.
    private func defaults() -> UserDefaults {
        let name = "SessionsSettingsTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func unsetSettingsAreWhatLunaAlwaysDid() {
        let d = defaults()
        for kind in AgentKind.allCases {
            #expect(SessionsSettings.defaultMode(kind, in: d) == AgentSession.defaultMode(kind))
            #expect(SessionsSettings.defaultModel(kind, in: d) == nil)
            #expect(SessionsSettings.defaultEffort(kind, in: d) == nil)
        }
        #expect(SessionsSettings.warmLimit(in: d) == 2)
        #expect(SessionsSettings.warmIdle(in: d) == .seconds(600))
        #expect(SessionsSettings.rowsKept(in: d) == 200)
        #expect(SessionsSettings.writesTranscriptNames(in: d))
        #expect(SessionsSettings.preferredTerminal(in: d) == nil)
    }

    @Test func theTestHostReadsNothing() {
        #expect(SessionsSettings.live == nil)
        #expect(AgentSession.maxMessages == 200)
        #expect(ClaudeWarmPool.limit == 2)
    }

    @Test func aDefaultModeIsKeptWhenTheEngineOffersIt() {
        let d = defaults()
        d.set("plan", forKey: SessionsSettings.modeKey(.claudeCode))
        d.set("read-only", forKey: SessionsSettings.modeKey(.codex))
        #expect(SessionsSettings.defaultMode(.claudeCode, in: d) == "plan")
        #expect(SessionsSettings.defaultMode(.codex, in: d) == "read-only")
        // Another engine's mode is not this one's.
        d.set("read-only", forKey: SessionsSettings.modeKey(.claudeCode))
        #expect(SessionsSettings.defaultMode(.claudeCode, in: d) == "default")
    }

    @Test func fullAccessIsNeverADefault() {
        let d = defaults()
        d.set("bypassPermissions", forKey: SessionsSettings.modeKey(.claudeCode))
        d.set("full-access", forKey: SessionsSettings.modeKey(.codex))
        #expect(SessionsSettings.defaultMode(.claudeCode, in: d) == "default")
        #expect(SessionsSettings.defaultMode(.codex, in: d) == "workspace-write")
        for kind in AgentKind.allCases {
            #expect(SessionsSettings.defaultableModes(kind).allSatisfy { !SessionsSettings.neverDefault.contains($0.id) })
            #expect(!SessionsSettings.defaultableModes(kind).isEmpty)
        }
    }

    @Test func aModelOrEffortNoLongerOfferedIsTheEnginesOwn() {
        let d = defaults()
        d.set("opus", forKey: SessionsSettings.modelKey(.claudeCode))
        d.set("gpt-9", forKey: SessionsSettings.modelKey(.codex))   // Codex has none built in
        d.set("high", forKey: SessionsSettings.effortKey(.claudeCode))
        d.set("max", forKey: SessionsSettings.effortKey(.codex))     // Codex stops at high
        #expect(SessionsSettings.defaultModel(.claudeCode, in: d) == "opus")
        #expect(SessionsSettings.defaultModel(.codex, in: d) == nil)
        #expect(SessionsSettings.defaultEffort(.claudeCode, in: d) == "high")
        #expect(SessionsSettings.defaultEffort(.codex, in: d) == nil)
        d.set("default", forKey: SessionsSettings.modelKey(.claudeCode))
        #expect(SessionsSettings.defaultModel(.claudeCode, in: d) == nil)
    }

    @Test func warmSparesAreClampedAndOnlyTheOfferedTimesCount() {
        let d = defaults()
        d.set(1, forKey: SessionsSettings.warmLimitKey)
        #expect(SessionsSettings.warmLimit(in: d) == 1)
        d.set(0, forKey: SessionsSettings.warmLimitKey)
        #expect(SessionsSettings.warmLimit(in: d) == 1)
        d.set(99, forKey: SessionsSettings.warmLimitKey)
        #expect(SessionsSettings.warmLimit(in: d) == 2)
        d.set(30, forKey: SessionsSettings.warmMinutesKey)
        #expect(SessionsSettings.warmIdle(in: d) == .seconds(1800))
        d.set(7, forKey: SessionsSettings.warmMinutesKey)
        #expect(SessionsSettings.warmIdle(in: d) == .seconds(600))
    }

    @Test func rowsKeptIsOneOfTheChoices() {
        let d = defaults()
        d.set(500, forKey: SessionsSettings.rowsKey)
        #expect(SessionsSettings.rowsKept(in: d) == 500)
        d.set(3, forKey: SessionsSettings.rowsKey)
        #expect(SessionsSettings.rowsKept(in: d) == 200)
    }

    @Test func transcriptNamesTurnOff() {
        let d = defaults()
        d.set(false, forKey: SessionsSettings.transcriptNamesKey)
        #expect(!SessionsSettings.writesTranscriptNames(in: d))
    }

    @Test func aPreferredTerminalMustBeAKnownOne() {
        let d = defaults()
        d.set("com.googlecode.iterm2", forKey: SessionsSettings.terminalKey)
        #expect(SessionsSettings.preferredTerminal(in: d) == "com.googlecode.iterm2")
        d.set("automatic", forKey: SessionsSettings.terminalKey)
        #expect(SessionsSettings.preferredTerminal(in: d) == nil)
        d.set("com.example.nope", forKey: SessionsSettings.terminalKey)
        #expect(SessionsSettings.preferredTerminal(in: d) == nil)
    }

    @Test func theChosenTerminalComesAfterTheSessionsOwnAndBeforeTheList() {
        let kitty = "net.kovidgoyal.kitty", ghostty = "com.mitchellh.ghostty", iterm = "com.googlecode.iterm2"
        #expect(TerminalOpener.target(own: iterm, running: [iterm, kitty], preferred: kitty) == iterm)
        #expect(TerminalOpener.target(own: nil, running: [ghostty, kitty], preferred: kitty) == kitty)
        #expect(TerminalOpener.target(own: nil, running: [ghostty, kitty], preferred: iterm) == ghostty)
        #expect(TerminalOpener.target(own: nil, running: [ghostty, kitty]) == ghostty)
        #expect(TerminalOpener.destination(own: nil, lunaBundleId: "luna", running: [kitty], preferred: kitty) == .app(kitty))
    }

    @Test func sessionsAndAgentsAreTwoPanes() {
        #expect(SettingsPane.sessions.rawValue == "sessions")
        #expect(SettingsPane.agents.rawValue == "agents")
        #expect(SettingsPane.sessions.title == "Sessions")
        #expect(SettingsPane.agents.title == "Agents")
    }
}

@Suite @MainActor struct ClearHistoryTests {
    @Test func onlyIdleSessionsAreCleared() async throws {
        let store = AgentSessionStore(archive: nil)
        let idle = UUID(), busy = UUID()
        var a = AgentSession(id: idle, kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/a"))
        a.status = .idle
        var b = AgentSession(id: busy, kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/b"))
        b.status = .working
        store.preview(a); store.preview(b)
        #expect(store.clearable.map(\.id) == [idle])
        #expect(store.clearHistory() == 1)
        #expect(store.sessions.map(\.id) == [busy])
    }
}

/// Agents: what is said under each way in, and where the pane sends you.
@Suite struct AgentsPaneTests {
    @Test func theKeyRowSaysWhatItPaysFor() {
        let chatOnly = AgentsPane.keyLine(.claude, apiRuns: false, hasKey: false)
        #expect(chatOnly.contains("notch's chat") && !chatOnly.contains("on a ticket"))
        let both = AgentsPane.keyLine(.codex, apiRuns: true, hasKey: true)
        #expect(both.contains("Codex · API on a ticket") && both.hasSuffix("in the Keychain"))
    }

    @Test func theAssistantAndHarnessesSendKeysToAgents() {
        #expect(AssistantPane.footnote(.claude, access: .apiKey).contains("Settings → Agents"))
        #expect(SessionsSettingsPane.startLine.contains("Luna session"))
    }
}
