import SwiftUI

/// A polish in the notch (Settings → Writing → Show suggestions: In the
/// notch): the card's content in the content column, the buddy on the rail.
/// The keys come through `WritingController`'s monitor while it shows.
struct WriteIslandView: View {
    let service: WritingService
    @Environment(WritingController.self) private var controller

    var body: some View {
        PolishCardView(service: service, inIsland: true) { key in controller.handle(key) }
            .padding(.leading, IslandConst.contentLeading - 10)
            .padding(.trailing, 18)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // The notch closed another way (esc, a click away): the polish ends with it.
            .onDisappear { service.close() }
    }
}
