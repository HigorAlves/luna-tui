import SwiftUI
import LunaDesign

/// A session's Live pages in its thread (Labs: Session tools), each a card
/// that opens its window; what you picked, once you did.
struct LivePageCards: View {
    let session: AgentSession
    @Environment(LivePageStore.self) private var store

    var body: some View {
        ForEach(store.pages(for: session.id)) { page in
            LivePageCard(page: page) { store.openWindow(page, from: session.title) }
        }
    }
}

/// "Live page · How the held card leaves · 3 options, A recommended", with Open.
struct LivePageCard: View {
    let page: LivePages.Page
    let onOpen: () -> Void

    /// "3 options · A · Fade recommended", or what you picked.
    nonisolated static func line(_ page: LivePages.Page) -> String {
        if let picked = page.picked { return "You picked \(picked)" }
        let n = page.options.count
        let rec = page.options.first(where: \.recommended).map { " · \($0.name) recommended" } ?? ""
        return "\(n) option\(n == 1 ? "" : "s")" + rec
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.on.rectangle").font(.system(size: 14)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Live page · \(page.title)").font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(Self.line(page)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(page.picked == nil ? "Open" : "Open again", action: onOpen)
                .buttonStyle(InspectorButtonStyle(tone: page.picked == nil ? .primary : .grey))
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WindowChrome.hairline))
        .help("Drawn in a web view with no network and no file access; the page can only point at an option, your click picks")
    }
}
