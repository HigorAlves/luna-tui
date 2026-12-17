import Testing
import LunaDesign
import SwiftUI
@testable import Luna
import LunaCore

/// The Agents window and the board had no motion at all: a card jumped to
/// its new column, the hover actions blinked in, the mode switch cut, the
/// thread's new turn appeared where it would land. They move on the
/// island's tokens now, and every site reads Reduce Motion.
@MainActor
struct AgentsMotionTests {

    private static let directories = ["Packages/LunaDesign/Sources/LunaDesign/Window", "Packages/LunaDesign/Sources/LunaDesign/Content"]

    @Test func noSwiftUILoopIsLeftInTheWindow() throws {
        for (path, source) in try sources() {
            let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            #expect(!code.contains { $0.contains("repeatForever") }, "\(path): loops go through LoopLayer")
            #expect(!code.contains { $0.contains("TimelineView(.animation") }, "\(path): nothing draws at display rate")
        }
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOfFile: path.hasPrefix("/") ? path : "\(repoRoot)/\(path)", encoding: .utf8)
    }

    private func sources() throws -> [(String, String)] {
        var out: [(String, String)] = try LunaSources.windowViews.map { ($0.path, try String(contentsOf: $0, encoding: .utf8)) }
        for directory in Self.directories {
            let files = try #require(FileManager.default.enumerator(atPath: "\(repoRoot)/\(directory)"))
            for case let file as String in files where file.hasSuffix(".swift") {
                out.append(("\(directory)/\(file)", try source("\(directory)/\(file)")))
            }
        }
        #expect(out.count > 15)
        return out
    }

    private var repoRoot: String {
        LunaSources.appRoot.path
    }
}
