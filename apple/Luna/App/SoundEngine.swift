import AVFoundation
import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Plays a sound by name: `SoundEngine` is not observable, so `Composition` hands the action in.
    @Entry var playSound: @MainActor (String) -> Void = { _ in }
}

/// What the pool asks of a player: `AVAudioPlayer` in the app, a stand-in in tests.
protocol SoundPlayer: AnyObject {
    var isPlaying: Bool { get }
    var volume: Float { get set }
    var currentTime: TimeInterval { get set }
    @discardableResult func prepareToPlay() -> Bool
    @discardableResult func play() -> Bool
}

extension AVAudioPlayer: SoundPlayer {}

/// Each sound's players, made the first time the sound plays.
///
/// Preparing three players for all 28 sounds up front cost about 0.75 s of
/// main thread at launch and held some 29 MB all day, mostly for sounds that
/// never played. A sound gets one player on its first play, and up to
/// `maxOverlap` only when it is asked to overlap itself.
///
/// Players are made, prepared and played on `queue` alone, so the main thread
/// never waits on a file or on the audio hardware coming up — and that
/// confinement is what makes the pool `Sendable`.
final class SoundPool: @unchecked Sendable {
    /// How many times one sound can overlap itself.
    static let maxOverlap = 3

    private let queue = DispatchQueue(label: "dev.higoralves.Luna.sound", qos: .userInitiated)
    private let make: @Sendable (String) -> (any SoundPlayer)?
    private var players: [String: [any SoundPlayer]] = [:]

    /// `make` returns a new, unprepared player for a sound, or nil when there is no such sound.
    init(make: @escaping @Sendable (String) -> (any SoundPlayer)?) {
        self.make = make
    }

    func play(_ name: String, volume: Float) {
        queue.async { [self] in
            guard let player = player(for: name) else { return }
            player.currentTime = 0
            player.volume = volume
            player.play()
        }
    }

    func setVolume(_ volume: Float) {
        queue.async { [self] in
            players.values.forEach { $0.forEach { $0.volume = volume } }
        }
    }

    /// Makes and prepares `name`'s first player ahead of its first play,
    /// without playing it. Preparing any one player also brings the audio
    /// hardware up — the 90 ms the first sound after launch would otherwise
    /// start late by, behind the greeting it belongs to.
    func warm(_ name: String) {
        queue.async { [self] in
            guard players[name] == nil, let player = make(name) else { return }
            player.prepareToPlay()
            players[name] = [player]
        }
    }

    /// Returns once everything asked so far has been done. Tests wait on it.
    func drain() { queue.sync {} }

    /// A player that is free; a new one while the sound has fewer than
    /// `maxOverlap`; or the first, cut short, as the fixed pool of three did.
    private func player(for name: String) -> (any SoundPlayer)? {
        let pool = players[name] ?? []
        if let free = pool.first(where: { !$0.isPlaying }) { return free }
        if pool.count < Self.maxOverlap, let new = make(name) {
            new.prepareToPlay()
            players[name, default: []].append(new)
            return new
        }
        return pool.first
    }
}

/// Plays the bundled WAVs, unless sound is off or the user is already looking
/// at Claude Code. Players are made on a sound's first play and then kept
/// prepared (`SoundPool`).
@MainActor
final class SoundEngine {
    static let shared = SoundEngine()

    /// Settings → General → Sound sets it (`IslandState.soundVolume`). The files are
    /// mastered loud, hence a default near an eighth of full scale.
    var volume: Float = 0.12 {
        didSet { pool.setVolume(volume) }
    }

    private let pool = SoundPool { name in
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "sounds") else { return nil }
        return try? AVAudioPlayer(contentsOf: url)
    }

    /// The greeting is the first thing heard, a quarter of a second after
    /// launch, in step with its animation: its player is the one made ahead.
    private init() { pool.warm("greet") }

    /// Bundle ids of terminals and editors Claude Code typically runs in.
    /// Used only to decide whether a sound would be redundant.
    static let terminalBundleIds: Set<String> = [
        "com.mitchellh.ghostty",
        "com.googlecode.iterm2",
        "com.apple.Terminal",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "org.alacritty",
        "co.zeit.hyper",
        "dev.warp.Warp-Stable",
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92",   // Cursor
    ]

    /// True when the frontmost app is the terminal running Claude Code.
    ///
    /// If you are already looking at the session, you can see what happened —
    /// the sound is just noise. The buddy still animates; only the audio is held.
    static var terminalIsFocused: Bool {
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return terminalBundleIds.contains(front)
    }

    /// Plays `name`.wav from the bundle's sounds folder.
    func play(_ name: String) {
        // Read here, not held: the island's state makes this engine while it loads (`IslandState.load`).
        let settings = IslandState.shared
        let muted = !settings.soundEnabled
            || (settings.muteWhenTerminalFocused && Self.terminalIsFocused)
        if !muted { pool.play(name, volume: volume) }
    }
}
