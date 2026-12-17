import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Sparkle updates the direct build from Luna's own site, never in the test
/// host or a Debug build, and the App Store build never sees it.
@Suite(.tags(.ui))
struct UpdaterTests {
    @Test func theFeedIsOnLunasOwnSite() {
        #expect(AppLinks.updatesFeed.absoluteString == "https://luna-sigma-nine.vercel.app/updates/appcast.xml")
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String == AppLinks.updatesFeed.absoluteString)
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUEnableSystemProfiling") as? Bool == false)
    }

    @Test func thePublicKeyIsSetOrVisiblyPending() throws {
        let key = try #require(Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)
        #expect(key == Updater.pendingPublicKey || Data(base64Encoded: key)?.count == 32)
    }

    @MainActor @Test func noUpdaterInTheTestHostOrADebugBuild() {
        #expect(UpdaterMode.decide(testHost: true, debug: false) == .off(.testHost))
        #expect(UpdaterMode.decide(testHost: true, debug: true) == .off(.testHost))
        #expect(UpdaterMode.decide(testHost: false, debug: true) == .off(.debugBuild))
        #expect(UpdaterMode.decide(testHost: false, debug: false) == .on)
        Updater.shared.start()
        #expect(Updater.shared.controller == nil)
        #expect(!Updater.shared.canCheck)
    }

    @Test func theChannelFollowsTheVersion() {
        #expect(UpdateChannel.of(version: "0.2.0-beta.3") == .beta)
        #expect(UpdateChannel.of(version: "0.2.0") == .stable)
        #expect(UpdateChannel.beta.allowedChannels == ["beta"])
        #expect(UpdateChannel.stable.allowedChannels.isEmpty)
        let v = AppVersion.from(["CFBundleShortVersionString": "0.2.0-beta.1", "CFBundleVersion": "65"])
        #expect(v.label == "0.2.0-beta.1 (65)" && v.channel == .beta)
        #expect(AppVersion.from([:]).label == "– (–)")
    }

    @Test func theAppStoreBuildNeverSeesSparkle() throws {
        var importers: [String] = []
        let files = try #require(FileManager.default.enumerator(atPath: "\(appRoot)/Luna"))
        for case let file as String in files where file.hasSuffix(".swift") {
            let text = try String(contentsOfFile: "\(appRoot)/Luna/\(file)", encoding: .utf8)
            guard text.contains("import Sparkle") else { continue }
            importers.append(file)
            let code = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("//") }
            #expect(code.first == "#if !APPSTORE", "\(file) imports Sparkle outside #if !APPSTORE")
            #expect(code.last == "#endif")
        }
        #expect(importers == ["App/Updates/Updater.swift"])
        let yml = try String(contentsOfFile: "\(appRoot)/project.yml", encoding: .utf8)
        func block(_ from: String, _ to: String) throws -> Substring {
            let a = try #require(yml.range(of: from))
            let b = try #require(yml.range(of: to, range: a.upperBound..<yml.endIndex))
            return yml[a.upperBound..<b.lowerBound]
        }
        for part in [try block("targetTemplates:", "\ntargets:"), try block("\n  LunaAppStore:\n", "\n  LunaTests:\n")] {
            #expect(!part.contains("Sparkle") && !part.contains("SUFeedURL") && !part.contains("SUPublicEDKey"))
        }
        let luna = try block("\n  Luna:\n", "\n  LunaAppStore:\n")
        #expect(luna.contains("- package: Sparkle"))
        #expect(yml.contains("exactVersion: 2.10.0"), "Sparkle is pinned to one version")
    }

    /// `apple/`, from this file's path.
    private var appRoot: String {
        LunaSources.appRoot.path
    }
}
