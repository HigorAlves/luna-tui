import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The session's pictures for Luna's own viewer: what you attached and what the agent read, ‹ › through them;
/// and what a drop on the composer becomes.
struct SessionPicturesTests {
    private func read(_ path: String) -> AgentMessage {
        AgentMessage(role: .tool, text: "", tool: ToolRecord(id: UUID().uuidString, kind: .read, label: "Read · \((path as NSString).lastPathComponent)", detail: path))
    }

    private func prompt(_ images: [String]) -> AgentMessage {
        var m = AgentMessage(role: .user, text: "look")
        m.images = images.map { URL(fileURLWithPath: $0) }
        return m
    }

    @Test func thePicturesInThreadOrderPromptsAndReads() {
        let messages = [prompt(["/a/one.png", "/a/two.jpg"]), read("/w/notes.md"), read("/w/shot.png"),
                        AgentMessage(role: .assistant, text: "ok"), prompt(["/a/three.png"])]
        let all = SessionPictures.all(messages)
        #expect(all.map(\.url.lastPathComponent) == ["one.png", "two.jpg", "shot.png", "three.png"])
        #expect(all.map(\.read) == [false, false, true, false], "a Read row's image is one the agent read")
    }

    @Test func theSameFileTwiceIsOnePicture() {
        let all = SessionPictures.all([read("/w/shot.png"), read("/w/shot.png")])
        #expect(all.count == 1)
    }

    @Test func aReadOfANonImageIsNoPicture() {
        #expect(SessionPictures.all([read("/w/App.swift")]).isEmpty)
    }

    @Test func stepsWrapRoundTheEnds() {
        #expect(SessionPictures.step(0, count: 3, forward: false) == 2)
        #expect(SessionPictures.step(2, count: 3, forward: true) == 0)
        #expect(SessionPictures.step(1, count: 3, forward: true) == 2)
        #expect(SessionPictures.step(0, count: 0, forward: true) == 0)
    }

    @Test func theCounterAndTheIndexOfOne() {
        let all = SessionPictures.all([prompt(["/a/one.png", "/a/two.png", "/a/three.png"])])
        #expect(SessionPictures.index(of: URL(fileURLWithPath: "/a/two.png"), in: all) == 1)
        #expect(SessionPictures.counter(2, count: 6) == "3 / 6")
    }

    @Test func zoomStaysBetweenItsBounds() {
        #expect(SessionPictures.zoomed(1, by: 0.25) == 1, "never smaller than the fit")
        #expect(SessionPictures.zoomed(4, by: 4) == SessionPictures.maxZoom)
        #expect(SessionPictures.zoomed(1, by: 2) == 2)
    }

    @Test func aDropBecomesAFolderAThumbnailOrAFile() {
        #expect(SessionPictures.dropped(URL(fileURLWithPath: "/w/src"), isFolder: true) == .folder)
        #expect(SessionPictures.dropped(URL(fileURLWithPath: "/w/shot.PNG"), isFolder: false) == .image)
        #expect(SessionPictures.dropped(URL(fileURLWithPath: "/w/hook.log"), isFolder: false) == .file)
    }

    @Test func theDropSaysHowMany() {
        #expect(SessionPictures.dropCaption(1) == "Drop to attach 1 file")
        #expect(SessionPictures.dropCaption(3) == "Drop to attach 3 files")
        #expect(SessionPictures.dropCaption(0) == "Drop to attach")
    }

    @Test func aFolderPillShowsItsPathFromHome() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(SessionPictures.folderLabel(URL(fileURLWithPath: home + "/Developer/luna")) == "~/Developer/luna")
        #expect(SessionPictures.folderLabel(URL(fileURLWithPath: "/opt/thing")) == "/opt/thing")
    }
}
