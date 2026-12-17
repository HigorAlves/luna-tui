import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

struct WindowTextTests {
    struct Node: TextNode {
        var role: String; var subrole: String? = nil; var text: String? = nil; var children: [Node] = []
    }

    @Test func theChipSaysAppKindAndSize() {
        let words = Array(repeating: "word", count: 1240).joined(separator: " ")
        #expect(WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: words).label
                == "Safari · page text · 1,240 words")
        #expect(WindowText(appName: "Xcode", bundleId: "com.apple.dt.Xcode", kind: .code,
                           text: "let a = 1\nlet b = 2\nprint(a + b) //sum\n").label
                == "Xcode · code · 12 words")
        #expect(WindowText(appName: "Notes", bundleId: nil, kind: .selection, text: "one two three").label
                == "Notes · selection · 3 words")
    }

    @Test func secureFieldsAreNeverRead() {
        let tree = Node(role: "AXWindow", children: [
            Node(role: "AXStaticText", text: "Sign in"),
            Node(role: "AXSecureTextField", text: "hunter2"),
            Node(role: "AXTextField", subrole: "AXSecureTextField", text: "hunter3"),
            Node(role: "AXGroup", subrole: "AXSecureTextField", children: [Node(role: "AXStaticText", text: "hunter4")]),
            Node(role: "AXGroup", children: [Node(role: "AXStaticText", text: "Forgot password?")]),
        ])
        let read = TextTreeWalker.collect(tree)
        #expect(read.text == "Sign in\nForgot password?")
        #expect(!read.text.contains("hunter"))
        #expect(!read.cut)
    }

    @Test func onlyTextRolesAreReadInReadingOrder() {
        let tree = Node(role: "AXWindow", children: [
            Node(role: "AXButton", text: "OK"),
            Node(role: "AXTextArea", text: "Body"),
            Node(role: "AXGroup", children: [Node(role: "AXTextField", text: "Field"), Node(role: "AXStaticText", text: "  ")]),
            Node(role: "AXStaticText", text: "End"),
        ])
        #expect(TextTreeWalker.collect(tree).text == "Body\nField\nEnd")
    }

    @Test func aLongPageIsCutAndSaysSo() {
        let tree = Node(role: "AXWebArea", children: (0..<50).map { Node(role: "AXStaticText", text: "Line \($0)") })
        let read = TextTreeWalker.collect(tree, limits: .init(nodes: 10, characters: 10_000, depth: 40))
        #expect(read.cut)
        #expect(read.text.split(separator: "\n").count < 10)

        let long = TextTreeWalker.collect(tree, limits: .init(nodes: 1_000, characters: 20, depth: 40))
        #expect(long.cut && long.text.count <= 20)

        var deep = Node(role: "AXStaticText", text: "Deep")
        for _ in 0..<5 { deep = Node(role: "AXGroup", children: [deep]) }
        let shallow = TextTreeWalker.collect(deep, limits: .init(nodes: 1_000, characters: 1_000, depth: 3))
        #expect(shallow.cut && shallow.text.isEmpty)
    }

    @Test func theBudgetCutsAtASentence() async {
        var calls = 0
        let text = "First sentence here. Second sentence here. Third one runs on and on."
        let fit = await ContextBudget.fit(text, tokens: 12) { calls += 1; return ContextBudget.estimate($0) }
        #expect(fit.cut)
        #expect(fit.text.hasSuffix("."))
        #expect(ContextBudget.estimate(fit.text) <= 12)
        #expect(calls > 0)
        let small = await ContextBudget.fit("Short.", tokens: 100) { ContextBudget.estimate($0) }
        #expect(small == (text: "Short.", cut: false))
        #expect(ContextBudget.tokens(forContext: 4096) == 1638)
    }

    @Test func theBudgetPrefersAParagraph() async {
        let text = "One paragraph ends here.\n\nThe next one is much longer and will not fit at all in this small budget"
        let fit = await ContextBudget.fit(text, tokens: 15) { ContextBudget.estimate($0) }
        #expect(fit == (text: "One paragraph ends here.", cut: true))
    }
}
