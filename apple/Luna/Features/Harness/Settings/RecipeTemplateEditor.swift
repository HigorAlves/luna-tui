import SwiftUI
import LunaDesign
import AppKit

/// The handle the sheet's Insert row types through: the placeholder goes at
/// the cursor, as typing would (undoable), into whichever editor it names.
@MainActor
final class RecipeTemplateHandle {
    fileprivate weak var textView: NSTextView?

    /// Puts `text` at the cursor (over a selection); false when no editor is up.
    @discardableResult
    func insert(_ text: String) -> Bool {
        guard let tv = textView else { return false }
        tv.window?.makeFirstResponder(tv)
        tv.insertText(text, replacementRange: tv.selectedRange())
        return true
    }
}

/// A template in monospace, its placeholders drawn as tokens in place: one
/// Luna fills in the accent's wash, one it doesn't in red with the spelling
/// squiggle under it (`RecipeEditing.tokens`). An `NSTextView` (TextKit 1, for
/// the layout manager's temporary attributes), since SwiftUI's editor can't
/// colour a range.
struct RecipeTemplateEditor: NSViewRepresentable {
    @Binding var text: String
    var known: Set<String> = HarnessRecipe.placeholders
    var handle: RecipeTemplateHandle? = nil
    var editable = true
    var label: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let tv = NSTextView(usingTextLayoutManager: false)
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 8, height: 8)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator
        tv.setAccessibilityLabel(label)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = tv
        context.coordinator.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        handle?.textView = tv
        tv.isEditable = editable
        tv.isSelectable = true
        if tv.string != text {
            tv.string = text
        }
        context.coordinator.highlight()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RecipeTemplateEditor
        weak var textView: NSTextView?

        init(_ parent: RecipeTemplateEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            parent.text = tv.string
            highlight()
        }

        /// Paints every placeholder again; what is typed after one is plain.
        func highlight() {
            guard let tv = textView, let storage = tv.textStorage else { return }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            let base: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
            let full = NSRange(location: 0, length: storage.length)
            let tokens = RecipeEditing.tokens(in: tv.string, known: parent.known)
            storage.beginEditing()
            storage.setAttributes(base, range: full)
            for t in tokens {
                storage.addAttributes(t.known ? Self.knownInk : Self.unknownInk, range: t.range)
            }
            storage.endEditing()
            tv.typingAttributes = base
            if let lm = tv.layoutManager {
                lm.removeTemporaryAttribute(.spellingState, forCharacterRange: full)
                for t in tokens where !t.known {
                    lm.addTemporaryAttribute(.spellingState, value: NSAttributedString.SpellingState.spelling.rawValue, forCharacterRange: t.range)
                }
            }
        }

        static var knownInk: [NSAttributedString.Key: Any] {
            [.backgroundColor: NSColor(SettingsTheme.accentWash), .foregroundColor: NSColor(SettingsTheme.accent)]
        }

        static var unknownInk: [NSAttributedString.Key: Any] {
            [.backgroundColor: NSColor(srgbRed: 229 / 255, green: 72 / 255, blue: 77 / 255, alpha: 0.15),
             .foregroundColor: NSColor(InspectorInk.removed)]
        }
    }
}

/// A placeholder drawn as the study's token, outside the editor: the error
/// line's suggestion, the reply's box when read only.
struct PlaceholderToken: View {
    let name: String
    var known = true

    var body: some View {
        Text("{{\(name)}}")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(known ? SettingsTheme.accent : InspectorInk.removed)
            .padding(.horizontal, 6).frame(height: 19)
            .background(known ? SettingsTheme.accentWash : Color(hex: "#E5484D").opacity(0.15), in: .rect(cornerRadius: 5, style: .continuous))
    }
}
