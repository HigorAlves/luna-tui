import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// The voice while a take records: loudness heard the way ears hear it, eased
/// so it doesn't flicker, and bars that swell from the middle.
@MainActor
struct VoiceWaveTests {

    // MARK: - Loudness

    @Test func loudnessIsMeasuredInDecibels() {
        #expect(VoiceLevel.normalized(rms: 0) == 0)
        #expect(VoiceLevel.normalized(rms: 0.001) == 0)                       // -60 dB: the room
        #expect(VoiceLevel.normalized(rms: 0.32) == 1)                        // -10 dB: speaking up
        let speech = VoiceLevel.normalized(rms: 0.024)                         // about -32 dB
        #expect(speech > 0.4 && speech < 0.6)
    }

    @Test func itRisesFastAndFallsGently() {
        let up = VoiceLevel.follow(current: 0, target: 1)
        let down = VoiceLevel.follow(current: 1, target: 0)
        #expect(up >= 0.6)
        #expect(down >= 0.75)          // still most of the way up after one step down
        #expect(VoiceLevel.follow(current: 0.5, target: 0.5) == 0.5)
    }

    // MARK: - The bars

    @Test func silenceIsALineOfDots() {
        let heights = VoiceWave.heights(level: 0, count: 27, phase: 1.3, maxHeight: 32)
        #expect(heights.allSatisfy { $0 == VoiceWave.minHeight })
    }

    @Test func aVoiceSwellsFromTheMiddle() {
        let heights = VoiceWave.heights(level: 0.9, count: 27, phase: 0, maxHeight: 32)
        #expect(heights.count == 27)
        #expect(heights.allSatisfy { $0 >= VoiceWave.minHeight && $0 <= 32 })
        #expect(heights[13] > heights[0] * 2)
        #expect(heights[13] > heights[26] * 2)
    }

    @Test func louderIsTaller() {
        let soft = VoiceWave.heights(level: 0.3, count: 27, phase: 2, maxHeight: 32)
        let loud = VoiceWave.heights(level: 0.9, count: 27, phase: 2, maxHeight: 32)
        #expect(zip(soft, loud).allSatisfy { $0 <= $1 })
        #expect(loud.reduce(0, +) > soft.reduce(0, +) * 2)
    }

    @Test func theViewMovesItsBarsToTheLevel() {
        let view = VoiceWaveView(frame: CGRect(x: 0, y: 0, width: 240, height: 32))
        view.layout()
        #expect(view.bars.count == VoiceWave.count)
        view.show(0.9)
        #expect(view.bars[VoiceWave.count / 2].bounds.height > VoiceWave.minHeight * 3)
        view.show(0)
        #expect(view.bars.allSatisfy { $0.bounds.height == VoiceWave.minHeight })
    }

    @Test func itsBarsTakeTheTintTheSurfaceGivesIt() {
        let view = VoiceWaveView(frame: CGRect(x: 0, y: 0, width: 240, height: 32))
        view.layout()
        #expect(view.bars.allSatisfy { NSColor(cgColor: $0.backgroundColor!)?.usingColorSpace(.sRGB)?.redComponent == 1 }, "white on the notch")
        view.tint = .systemBlue
        let blue = NSColor.systemBlue.usingColorSpace(.sRGB)!
        #expect(view.bars.allSatisfy { NSColor(cgColor: $0.backgroundColor!)?.usingColorSpace(.sRGB).map { abs($0.blueComponent - blue.blueComponent) < 0.01 && abs($0.redComponent - blue.redComponent) < 0.01 } == true })
    }

    /// A session's composer listens with the notch's wave, never a still symbol of its own.
    @Test func theSessionComposerListensWithTheNotchsWave() throws {
        let source = try String(contentsOfFile: LunaSources.path("Features/Sessions/Window/AgentComposer.swift"), encoding: .utf8)
        #expect(source.contains("VoiceWave(level: voice.level"))
        #expect(!source.contains("Image(systemName: \"waveform\")"))
    }
}
