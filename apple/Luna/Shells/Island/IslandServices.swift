import BuddyEngine
import Foundation

/// What the island's window and its parts (`IslandWindowController`, `BuddyDrag`, `BuddyPetting`,
/// `IslandMonitors`, `IslandSnapWiring`, `IslandFocusWiring`, `IslandDropZone`) work with, handed
/// in once by whoever builds the controller. The defaults are the app's own objects; a test or a
/// second island passes its own.
@MainActor
struct IslandServices {
    var state: IslandState = .shared
    var pomodoro: PomodoroEngine = .shared
    var focus: FocusSession = .shared
    var board: BoardStore = .shared
    var sounds: SoundEngine = .shared
    var scenes: SceneTriggers = .shared
    var snap: SnapService = .shared
    var footprint: SnapFootprint = .shared
    var inbox: InboxDeck = .shared
    var chat: ChatDeck = .shared
    var ask: AskController = .shared
    var writing: WritingService = .shared
    var speak: SpeakController = .shared
    var hotkey: IslandHotkey = .shared
    var upload: UploadSequenceEngine = .shared
}
