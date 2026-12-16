import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// What `IdleCostTests` pins for the input loop, read off the sources for
/// the island's views and the two services that follow the queue and a
/// focus: no display-rate clock and no fast periodic one on the island's
/// surfaces, and no clock at all, at rest, in `InboxDeck` and `FocusSession`
/// (they hear their sources change and set one-shot timers, never a
/// repeating one or a loop that sleeps).
struct IslandRestScanTests {

    /// The only display-rate clocks the island may draw on, each for as long
    /// as what it moves lasts: a file going up (paused otherwise), and the
    /// ticker's shimmer, which no island view mounts today. A new one here
    /// is a new idle cost: answer for it, or use Core Animation (`LoopLayer`).
    static let displayRateAllowed: [String: Int] = [
        "UploadViews.swift": 1,      // the upload card's bar, paused with no upload
        "IslandRootView.swift": 1,   // the buddy riding the upload bar, only while uploading
        "TickerView.swift": 1,       // the shimmer; not mounted by any island view
    ]

    /// A periodic clock on the island ticks no faster than this.
    static let slowestPeriod: Double = 30

    @Test func theIslandHasNoDisplayRateClockOfItsOwn() throws {
        for (name, text) in try islandViews() + sources(in: "Packages/LunaDesign/Sources/LunaDesign/Notch") + sources(in: "Packages/LunaDesign/Sources/LunaDesign/Content") {
            let found = count(of: "TimelineView(.animation", in: text)
            #expect(found <= Self.displayRateAllowed[(name as NSString).lastPathComponent, default: 0],
                    "\(name): a display-rate TimelineView on the island")
        }
    }

    @Test func theIslandsPeriodicClocksTickHalfAMinuteAtMost() throws {
        let periodic = try NSRegularExpression(pattern: #"TimelineView\(\s*\.periodic\(from:[^,]+,\s*by:\s*([0-9.]+)"#)
        for (name, text) in try islandViews() + sources(in: "Packages/LunaDesign/Sources/LunaDesign/Notch") + sources(in: "Packages/LunaDesign/Sources/LunaDesign/Content") {
            let range = NSRange(text.startIndex..., in: text)
            for match in periodic.matches(in: text, range: range) {
                let by = Double((text as NSString).substring(with: match.range(at: 1))) ?? 0
                #expect(by >= Self.slowestPeriod, "\(name): a TimelineView ticking every \(by) s")
            }
        }
    }

    /// At rest the deck and the focus session run nothing: no repeating
    /// timer, no publisher clock, no loop that sleeps.
    @Test(arguments: ["Luna/Features/Inbox/Live/InboxDeck.swift", "Luna/Features/Focus/Live/FocusSession.swift"])
    func nothingTicksAtRest(_ path: String) throws {
        let text = try String(contentsOfFile: "\(repoRoot)/\(path)", encoding: .utf8)
        let code = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in
                // Comments say "while it shows"; only code counts.
                guard let slash = line.range(of: "//") else { return line }
                return line[..<slash.lowerBound]
            }
        let joined = code.joined(separator: "\n")
        #expect(!joined.contains("repeats: true"), "\(path): a repeating Timer")
        #expect(!joined.contains("Timer.publish"), "\(path): a Combine clock")
        #expect(!joined.contains("repeating:"), "\(path): a repeating dispatch timer")
        for (i, line) in code.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("while ") || trimmed.hasPrefix("repeat {") || trimmed == "repeat" else { continue }
            let body = code[i..<min(code.count, i + 12)].joined(separator: "\n")
            #expect(!body.contains("sleep"), "\(path):\(i + 1): a loop that sleeps")
        }
    }

    // MARK: - Reading the sources

    private func count(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    private func islandViews() throws -> [(String, String)] {
        let out = try LunaSources.islandViews.map { ($0.path, try String(contentsOf: $0, encoding: .utf8)) }
        #expect(!out.isEmpty, "the island's views were found")
        return out
    }

    private func sources(in directory: String) throws -> [(String, String)] {
        var out: [(String, String)] = []
        let files = try #require(FileManager.default.enumerator(atPath: "\(repoRoot)/\(directory)"))
        for case let file as String in files where file.hasSuffix(".swift") {
            out.append((file, try String(contentsOfFile: "\(repoRoot)/\(directory)/\(file)", encoding: .utf8)))
        }
        #expect(!out.isEmpty, "the island's views were found")
        return out
    }

    private var repoRoot: String {
        // LunaTests/Animation/IslandRestScanTests.swift -> apple/, the Xcode project root
        LunaSources.appRoot
            .path
    }
}
