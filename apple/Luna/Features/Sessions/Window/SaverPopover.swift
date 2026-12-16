import SwiftUI
import LunaDesign

/// The Saver chip's popover, PandaCode's token saver
/// (docs/design/agents/agents-page.html#composer): the packs, Caveman's level,
/// the estimate, "Start new threads like this", "Turn all off".
struct SaverPopover: View {
    @Binding var state: TokenSaver.State
    @State private var asDefault = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Token saver").font(.system(size: 13, weight: .semibold))
                Spacer()
                let saved = TokenSaver.estimate(state.packs, level: state.level)
                Text(saved == 0 ? "Off" : "−\(saved)%").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .help("Applies to this session. Guidance rides along with your next message, then every few messages. Savings are estimates from each project's benchmarks.")
            ForEach(TokenSaver.Pack.allCases, id: \.self) { pack in
                Toggle(isOn: Binding(get: { state.packs.contains(pack) }, set: { on in
                    if on { state.packs.append(pack) } else { state.packs.removeAll { $0 == pack } }
                })) {
                    Text(pack.title)
                }
                .toggleStyle(.switch).controlSize(.small)
                .help(pack.summary)
                .padding(.horizontal, 14).padding(.vertical, 5)
                if pack == .caveman, state.packs.contains(.caveman) {
                    ThemedSegments(segments: TokenSaver.Level.allCases.map { ThemedSegment(id: $0, label: $0.label) }, selection: $state.level)
                        .padding(.horizontal, 14).padding(.bottom, 4)
                }
            }
            Divider().padding(.top, 6)
            HStack {
                Toggle("Start new sessions like this", isOn: $asDefault).toggleStyle(.checkbox)
                    .onChange(of: asDefault) { _, on in TokenSaver.save(defaults: on ? state : nil) }
                Spacer()
                Button("Turn all off") { state.packs = [] }.buttonStyle(.borderless).disabled(state.packs.isEmpty)
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: 320)
        .onAppear { asDefault = TokenSaver.savedDefaults().packs == state.packs && !state.packs.isEmpty }
    }
}
