import AVFAudio
import CoreMedia
import Foundation
import Observation
import QuartzCore
import Speech

/// One take, as the recognizer heard it.
struct SpokenTake: Equatable, Sendable {
    var text: String
    var words: [SpokenWord]
    var seconds: TimeInterval
}

/// Where a take's words come from: the microphone in the app, a fake in tests.
@MainActor
protocol SpeechSource: AnyObject {
    var volatileText: String { get }
    /// What the recognizer has settled on so far this take, joined.
    var settledText: String { get }
    var level: Float { get }
    func start(locale: Locale) async throws
    func stop() async -> SpokenTake
}

extension SpeechSource {
    /// A source that does not say settles nothing until its take ends.
    var settledText: String { "" }
}

/// The microphone into Apple's on-device recognizer (`SpeechAnalyzer` with a
/// `SpeechTranscriber`), only while the talk key is held. Nothing is recorded:
/// the audio goes to the recognizer and nowhere else, and the engine is let go
/// after every take.
@MainActor
@Observable
final class SpeechSession: SpeechSource {
    enum Failure: Error, Equatable, LocalizedError {
        case testHost, microphoneDenied, unsupportedLanguage, noMicrophone

        var errorDescription: String? {
            switch self {
            case .testHost: "No microphone in tests."
            case .microphoneDenied: "Luna needs the microphone: System Settings → Privacy & Security → Microphone."
            case .unsupportedLanguage: "Your Mac can't transcribe this language on device yet."
            case .noMicrophone: "No microphone is available."
            }
        }
    }

    /// What is being said now, before the recognizer settles on it.
    private(set) var volatileText = ""
    /// What the recognizer has settled on so far: Ask shows it white, the rest grey.
    private(set) var settledText = ""
    /// The microphone's loudness, 0…1, about twenty times a second while listening.
    private(set) var level: Float = 0
    private(set) var isListening = false

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var resultsTask: Task<Void, Never>?
    @ObservationIgnored private var finals: [AttributedString] = []
    @ObservationIgnored private var startedAt: Date?

    func start(locale: Locale) async throws {
        guard !HookServer.isTestHost else { throw Failure.testHost }
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.microphoneDenied }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw Failure.unsupportedLanguage
        }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
        // The language's model, the first time: Apple downloads it once.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure.unsupportedLanguage
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)

        finals = []
        volatileText = ""
        settledText = ""
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    if result.isFinal {
                        self.finals.append(result.text)
                        self.settledText = self.finals.map { String($0.characters) }.joined(separator: " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        self.volatileText = ""
                    } else {
                        self.volatileText = String(result.text.characters)
                    }
                }
            } catch {}
        }

        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let engine = AVAudioEngine()
        do {
            try await analyzer.start(inputSequence: stream)
            let input = engine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.channelCount > 0, let converter = AVAudioConverter(from: inputFormat, to: format) else {
                throw Failure.noMicrophone
            }
            let tap = AudioTap(converter: converter, format: format, continuation: continuation) { [weak self] level in
                Task { @MainActor in self?.level = level }
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: Self.tapBlock(tap))
            engine.prepare()
            try engine.start()
        } catch {
            // Nothing is left listening when a take can't start.
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            continuation.finish()
            await analyzer.cancelAndFinishNow()
            resultsTask?.cancel()
            resultsTask = nil
            throw error
        }

        self.engine = engine
        self.analyzer = analyzer
        self.continuation = continuation
        startedAt = Date()
        isListening = true
    }

    func stop() async -> SpokenTake {
        let seconds = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        continuation?.finish()
        continuation = nil
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await resultsTask?.value
        analyzer = nil
        resultsTask = nil
        isListening = false
        level = 0
        let text = finals.map { String($0.characters) }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let take = SpokenTake(text: text, words: SpokenWord.words(from: finals), seconds: seconds)
        finals = []
        volatileText = ""
        settledText = ""
        startedAt = nil
        return take
    }

    /// The tap runs on the audio thread: its block is made outside the main actor.
    private nonisolated static func tapBlock(_ tap: AudioTap) -> AVAudioNodeTapBlock {
        { buffer, _ in tap.process(buffer) }
    }
}

/// The audio thread's side: each buffer's loudness, then the buffer converted
/// to the recognizer's format and handed over.
private final class AudioTap: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let onLevel: @Sendable (Float) -> Void
    private var envelope: Float = 0
    private var lastLevel: CFTimeInterval = 0

    init(converter: AVAudioConverter, format: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation,
         onLevel: @escaping @Sendable (Float) -> Void) {
        self.converter = converter
        self.format = format
        self.continuation = continuation
        self.onLevel = onLevel
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        if let data = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            // The loudness of each 1024-frame window eases the envelope, so a
            // long buffer still moves it as the voice moved, not in one jump.
            let frames = Int(buffer.frameLength)
            var start = 0
            while start < frames {
                let end = min(frames, start + 1024)
                var sum: Float = 0
                for i in start..<end { sum += data[i] * data[i] }
                envelope = VoiceLevel.follow(current: envelope, target: VoiceLevel.normalized(rms: (sum / Float(end - start)).squareRoot()))
                start = end
            }
            // At most about sixty a second: the wave moves between them on its own.
            let now = CACurrentMediaTime()
            if now - lastLevel >= 1.0 / 60 {
                onLevel(envelope)
                lastLevel = now
            }
        }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, out.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: out)) }
    }
}

extension SpokenWord {
    /// Words with the time they were said, from the recognizer's results. A
    /// run that holds several words shares its time between them.
    static func words(from results: [AttributedString]) -> [SpokenWord] {
        var out: [SpokenWord] = []
        var clock: TimeInterval = 0
        for result in results {
            for run in result.runs {
                let text = String(result[run.range].characters)
                let pieces = text.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !pieces.isEmpty else { continue }
                let start: TimeInterval, end: TimeInterval
                if let range = run.audioTimeRange {
                    start = range.start.seconds
                    end = range.end.seconds
                } else {
                    start = clock
                    end = clock + 0.3 * Double(pieces.count)
                }
                let step = (end - start) / Double(pieces.count)
                for (i, piece) in pieces.enumerated() {
                    out.append(SpokenWord(text: piece, start: start + step * Double(i), end: start + step * Double(i + 1)))
                }
                clock = end
            }
        }
        return out
    }
}
