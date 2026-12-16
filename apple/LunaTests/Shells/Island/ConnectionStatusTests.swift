import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Quick settings says what each connection actually knows, and a failing
/// one opens the place to fix it (docs/design/island/island-redesign.html).
@Suite
struct ConnectionStatusTests {

    private func all(sessions: Int = 0, mod: Bool = true, chat: AssistantRoute = .engine(.onDevice, notice: nil),
                     calendar: CalendarAccessState = .authorized,
                     github: String? = "HigorAlves", followed: [Integration: Bool] = [:]) -> [ConnectionStatus] {
        ConnectionStatus.all(sessions: sessions, modInstalled: mod, chat: chat, calendar: calendar,
                             githubLogin: github, followed: followed)
    }

    @Test func claudeCodeSaysHowManySessions() {
        #expect(all(sessions: 3).first == ConnectionStatus(name: "Claude Code", ok: true, detail: "3 sessions", action: .settings(.mod)))
        #expect(all(sessions: 1).first?.detail == "1 session")
        #expect(all(sessions: 0).first?.detail == "mod installed")
        #expect(all(mod: false).first == ConnectionStatus(name: "Claude Code", ok: false, detail: "mod not installed", action: .settings(.mod)))
    }

    /// The chat works whenever the router finds an engine, and names it.
    @Test func chatNamesItsEngine() {
        #expect(all().first { $0.name == "Chat" }
                == ConnectionStatus(name: "Chat", ok: true, detail: "On this Mac", action: .settings(.assistant)))
        #expect(all(chat: .engine(.claude, notice: nil)).first { $0.name == "Chat" }?.detail == "Claude")
    }

    /// Otherwise it says why, and opens Settings → Assistant.
    @Test func chatSaysWhyNothingAnswers() {
        #expect(all(chat: .unavailable(.notReady(.claude, .apiKey))).first { $0.name == "Chat" }
                == ConnectionStatus(name: "Chat", ok: false, detail: "no Claude key", action: .settings(.assistant)))
        let reasons: [AssistantUnavailable] = [.apple(.deviceNotEligible), .apple(.appleIntelligenceNotEnabled), .apple(.modelNotReady)]
        for reason in reasons {
            let chat = all(chat: .unavailable(reason)).first { $0.name == "Chat" }
            #expect(chat?.ok == false && chat?.detail == reason.short && !reason.short.isEmpty)
        }
    }

    @Test func calendarAndGitHubSayWhere() {
        #expect(all(calendar: .denied).first { $0.name == "Calendar" }?.detail == "access off")
        #expect(all(calendar: .notDetermined).first { $0.name == "Calendar" }?.action == .tab(.today))
        #expect(all(github: nil).first { $0.name == "GitHub" } == ConnectionStatus(name: "GitHub", ok: false, detail: "not connected", action: .settings(.machine)))
        #expect(all().first { $0.name == "GitHub" }?.detail == "@HigorAlves")
    }

    @Test func followedIntegrationsOpenTheirCards() {
        #expect(all(followed: [.vercel: true]).first { $0.name == "Vercel" }
                == ConnectionStatus(name: "Vercel", ok: true, detail: "", action: .integration(.vercel)))
        #expect(all(followed: [.vercel: false]).first { $0.name == "Vercel" }
                == ConnectionStatus(name: "Vercel", ok: false, detail: "needs its key", action: .settings(.vercel)))
    }
}
