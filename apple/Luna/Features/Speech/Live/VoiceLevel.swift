import Foundation

/// How loud the voice is, as the wave shows it: decibels mapped to 0…1 (ears
/// hear loudness that way, not as raw amplitude), eased so it rises with a
/// word at once and falls back gently instead of flickering between syllables.
enum VoiceLevel {
    /// -55 dB is the room; -10 dB is speaking up.
    static let floor: Float = -55
    static let ceiling: Float = -10

    static func normalized(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        return min(1, max(0, (db - floor) / (ceiling - floor)))
    }

    /// One step of the envelope towards `target`: most of the way up, a fifth of the way down.
    static func follow(current: Float, target: Float) -> Float {
        current + (target - current) * (target > current ? 0.65 : 0.2)
    }
}
