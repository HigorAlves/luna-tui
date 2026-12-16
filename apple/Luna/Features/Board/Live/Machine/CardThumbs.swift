import AppKit
import LunaMachine
import Observation

/// The cards' evidence thumbnails, read through the machine with Luna's token as a card shows, once each, and kept in memory only
/// (the newest 60). Nothing reads them again by itself; one that can't be read stays a plain tile.
@MainActor
@Observable
final class CardThumbs {
    static let shared = CardThumbs(source: { BoardStore.shared.tickets })

    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var tried: [String] = []
    @ObservationIgnored private let source: @MainActor () -> (any MachineTicketsSource)?
    static let kept = 60

    init(source: @escaping @MainActor () -> (any MachineTicketsSource)?) { self.source = source }

    func load(_ thumb: BoardMachineFacts.Thumb) async {
        guard !tried.contains(thumb.href), let source = source(), source.refusal == nil else { return }
        tried.append(thumb.href)
        let wire = EvidenceThumb(href: thumb.href, kind: EvidenceThumb.Kind(rawValue: thumb.kind) ?? .unknown, label: thumb.label)
        guard let data = try? await source.ask({ try await $0.thumbnail(wire) }), let image = NSImage(data: data) else { return }
        images[thumb.href] = image
        while tried.count > Self.kept {
            images[tried.removeFirst()] = nil
        }
    }
}
