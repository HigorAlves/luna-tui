import Testing
import Foundation
import Observation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The chat's deck: its suggestions worked out once and kept until what they
/// are drawn from changes — never on a key typed into the field — and the
/// moment the clock alone changes them.
@MainActor
struct ChatDeckTests {

    @MainActor @Observable final class Source {
        var count = 0
        var unread = ""
    }

    /// Kept until a source it read changes: a change to anything else (the
    /// draft being typed) works nothing out again.
    @Test func aKeptValueIsWorkedOutOnlyWhenWhatItReadChanges() {
        let source = Source()
        let kept = TrackedValue<Int>()
        let make = { (source.count * 10, until: Date?.none) }
        #expect(kept.value(make) == 0)
        source.unread = "typing"
        #expect(kept.value(make) == 0 && kept.computed == 1, "a key typed is not a source")
        source.count = 2
        #expect(kept.value(make) == 20 && kept.computed == 2)
        #expect(kept.value(make) == 20 && kept.computed == 2)
    }

    /// The clock passing the moment it gave works it out again.
    @Test func aKeptValueExpiresAtItsMoment() {
        let kept = TrackedValue<String>()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(kept.value(now: t0) { ("early", until: t0.addingTimeInterval(60)) } == "early")
        #expect(kept.value(now: t0.addingTimeInterval(59)) { ("late", until: nil) } == "early")
        #expect(kept.value(now: t0.addingTimeInterval(60)) { ("late", until: nil) } == "late")
    }

    /// A view drawing it from the cache is told when it is to be worked out
    /// anew, and only then: not for a change to something it never read.
    @Test func aViewIsToldOnlyWhenItChanges() async {
        let source = Source()
        let kept = TrackedValue<Int>()
        _ = kept.value { (source.count, until: nil) }
        let told = Box(0)
        // Read from the cache: what a view observes is the deck's own.
        withObservationTracking { _ = kept.value { (source.count, until: nil) } } onChange: { told.value += 1 }
        source.unread = "x"
        #expect(told.value == 0)
        source.count = 1
        #expect(told.value == 1)
        #expect(kept.value { (source.count, until: nil) } == 1 && kept.computed == 2)
    }

    /// Chat leaving the island (another tab, closed) drops a take that was
    /// typing into its field: the microphone off, its words nowhere.
    @Test(.tags(.ui)) func leavingChatDropsItsTake() {
        let dropped = Box(0)
        let deck = ChatDeck(state: .shared, dropTake: { dropped.value += 1 })
        deck.islandShows(.prompt, open: true)
        deck.islandShows(.conversation, open: true)
        #expect(dropped.value == 0, "still Chat")
        deck.islandShows(.overview, open: true)
        #expect(dropped.value == 1)
        deck.islandShows(.prompt, open: true)
        deck.islandShows(.prompt, open: false)
        #expect(dropped.value == 2, "the island closed")
    }

    /// The next event coming within two hours, then starting: the two moments
    /// "What's next on my calendar?" comes and goes by the clock alone.
    @Test func theSuggestionsChangeWithTheNextEvent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(ChatDeck.suggestionsChange(after: now, nextEventMinutes: nil) == nil)
        #expect(ChatDeck.suggestionsChange(after: now, nextEventMinutes: 150) == now.addingTimeInterval(30 * 60))
        #expect(ChatDeck.suggestionsChange(after: now, nextEventMinutes: 12) == now.addingTimeInterval(12 * 60))
    }

    /// Luna's state is offered only when Apple answers; "this" about a window
    /// only when it reaches what answers.
    @Test(.tags(.ui)) func theFactsSayWhatTheNextAnswerCanKnow() {
        let state = IslandState.shared
        let saved = (state.promptContext, state.assistantEngine)
        defer { (state.promptContext, state.assistantEngine) = saved }
        state.promptContext = .window(appName: "Safari", title: "Guide", url: "https://swift.org")
        state.assistantEngine = .auto
        let deck = ChatDeck(state: state)
        let apple = deck.facts(route: .engine(.onDevice, notice: nil))
        #expect(apple.statusAnswers && apple.thisReads)
        let fallback = deck.facts(route: .engine(.claude, notice: nil))
        #expect(!fallback.statusAnswers && !fallback.thisReads)
        state.assistantEngine = .claude
        #expect(deck.facts(route: .engine(.claude, notice: nil)).thisReads, "Claude chosen reads \"this\"")
        state.assistantEngine = .auto
        state.promptContext = .file(name: "notes.txt", fileURL: nil)
        #expect(deck.facts(route: .engine(.claude, notice: nil)).thisReads, "a dropped file goes with the message")
    }
}
