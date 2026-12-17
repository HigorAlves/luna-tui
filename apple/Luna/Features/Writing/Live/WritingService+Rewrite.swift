import Foundation

/// Rewrite, on the card: a tone at a time, up to three versions, and never
/// one that adds a name, a number or a day the user didn't write.
extension WritingService {
    static let maxVersions = 3

    /// ⇥: from the fixes to a rewrite in the app's tone, and back.
    func switchMode() {
        guard let s = session else { return }
        if case .rewrite = s.mode {
            update { $0.mode = .fixes; $0.rewriteNote = nil }
            rewriteTask?.cancel()
        } else {
            rewrite(s.defaultTone)
        }
    }

    /// A rewrite of the fixed text in `tone`. `another` keeps the versions so far.
    func rewrite(_ tone: Tone, another: Bool = false) {
        guard let s = session else { return }
        let source = s.fixedText
        update {
            $0.mode = .rewrite(tone)
            $0.rewriteNote = nil
            if !another { $0.rewrites = []; $0.rewriteIndex = 0 }
        }
        guard let context = context(for: source) else {
            update { $0.rewriteNote = "Rewrite needs Apple Intelligence." }
            return
        }
        let target = tone == .translate
            ? TranslateTarget.pick(textLanguage: context.language, preferred: Locale.preferredLanguages) : nil
        if tone == .translate, target == nil {
            update { $0.rewriteNote = "Add a second language in System Settings → Language & Region to translate." }
            return
        }
        rewriteTask?.cancel()
        rewriteTask = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<2 {
                let text: String
                do {
                    text = try await self.model.rewrite(source, tone: tone, target: target, context: context)
                } catch {
                    guard !(error is CancellationError), !Task.isCancelled else { return }
                    self.update { $0.rewriteNote = "Couldn't rewrite this: \(error.localizedDescription)" }
                    return
                }
                guard !Task.isCancelled else { return }
                let added = FactGuard.addedFacts(original: source, rewrite: text, dates: tone != .translate)
                if added.isEmpty, !text.isEmpty {
                    self.update { s in
                        s.rewrites.append(text)
                        if s.rewrites.count > Self.maxVersions { s.rewrites.removeFirst(s.rewrites.count - Self.maxVersions) }
                        s.rewriteIndex = s.rewrites.count - 1
                    }
                    return
                }
            }
            self.update { $0.rewriteNote = "Couldn't rewrite it without adding details you didn't write." }
        }
    }

    /// R: one more version in the same tone.
    func anotherVersion() {
        guard case .rewrite(let tone)? = session?.mode else { return }
        rewrite(tone, another: true)
    }

    /// ← →: between the versions so far.
    func showVersion(_ delta: Int) {
        update { s in
            guard !s.rewrites.isEmpty else { return }
            s.rewriteIndex = min(max(s.rewriteIndex + delta, 0), s.rewrites.count - 1)
        }
    }

    /// 1…6: a tone by its place in `Tone.allCases`.
    func pickTone(_ index: Int) {
        guard Tone.allCases.indices.contains(index) else { return }
        rewrite(Tone.allCases[index])
    }

    /// A rewrite with no card: Shortcuts' "Rewrite Text". The text as it was when none can be made.
    func autoRewrite(_ text: String, tone: Tone) async -> String {
        let scratch = self.scratch()
        scratch.polish(SourcedText(text: text, origin: .service))
        await scratch.waitForModel()
        scratch.rewrite(tone)
        await scratch.waitForRewrite()
        return scratch.session.flatMap { $0.rewrites.last } ?? text
    }

    /// For tests: the rewrite on its way, finished.
    func waitForRewrite() async {
        await rewriteTask?.value
    }
}
