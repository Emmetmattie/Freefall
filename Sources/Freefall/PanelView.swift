import SwiftUI
import FreefallCore

/// Floats over everything and takes typing without activating the app, so the user's app stays in front.
final class Panel: NSPanel {
    private var mayBeKey = true
    override var canBecomeKey: Bool { mayBeKey }

    func giveBackKeyboard() {
        guard isKeyWindow else { return }
        mayBeKey = false
        orderOut(nil)
        orderFrontRegardless()
        mayBeKey = true
    }
}

struct PanelView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var agent: Agent
    @ObservedObject var live: LiveConversation
    @ObservedObject var overlay: Overlay
    @ObservedObject var wake: WakeWord
    @ObservedObject var store: Store
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PulseDot(color: color, active: live.state != .off)
                Text(status).font(.callout.weight(.medium))
                Spacer()
                if agent.phase != .idle, !agent.providerName.isEmpty {
                    Text(agent.providerName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        .help("Provider in use")
                }
                if agent.cost > 0 {
                    Text(String(format: "~$%.3f", agent.cost)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .help("Estimated API cost of this session")
                }
                if !overlay.shapes.isEmpty { icon("eraser", "Clear drawings") { overlay.clear() } }
                icon("square.and.pencil", "New session") { app.newSession() }
                icon("gearshape", "Settings") { app.showSettings() }
                icon("xmark", "Hide") { app.hide() }
            }

            if !store.hasKey {
                Button("Add an API key to begin") { app.showSettings() }.buttonStyle(.borderedProminent)
            }
            if let q = agent.approval {
                VStack(alignment: .leading, spacing: 8) {
                    Text(q).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Don't allow") { agent.answerApproval(false) }
                        Button("Allow") { agent.answerApproval(true) }.buttonStyle(.borderedProminent)
                    }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
            }
            if let e = agent.error ?? live.problem ?? wake.problem {
                Text(e).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if live.state == .on, !live.heard.isEmpty || !live.saying.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !live.heard.isEmpty { Text(live.heard).foregroundStyle(.secondary) }
                    if !live.saying.isEmpty { Text(live.saying) }
                }
                .font(.callout).lineLimit(6).fixedSize(horizontal: false, vertical: true)
            } else if agent.error == nil, !agent.said.isEmpty {
                Text(agent.said).font(.callout).lineLimit(8).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button { app.toggleVoice() } label: {
                    Image(systemName: live.state == .off ? "waveform" : "waveform.circle.fill").frame(width: 18)
                        .foregroundStyle(live.state == .off ? Color.secondary : .red)
                }
                .buttonStyle(.plain).help(live.state == .off ? "Start live conversation (⌘D)" : "End live conversation (⌘D)")
                .accessibilityLabel(live.state == .off ? "Start live conversation" : "End live conversation")
                TextField(live.state == .off ? "What should I do?" : "Just talk, or type here", text: $app.draft)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit { app.submit() }
                if agent.isRunning || agent.phase != .idle {
                    Button("Stop") { app.stop() }.tint(.red).buttonStyle(.borderedProminent).controlSize(.small)
                        .help("Or press Esc twice")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
        }
        .padding(14)
        .frame(width: 400)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.12)))
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { app.resize($0) }
        .onChange(of: app.focusRequest) { focused = true }
    }

    private func icon(_ name: String, _ label: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: name) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
    }
    private var status: String {
        if agent.approval != nil { return "Needs your OK" }
        switch agent.phase {
        case .thinking: return "Thinking"
        case .acting: return "Working"
        case .idle: return live.state == .off ? (wake.listening ? "Say “Jarvis”" : "Ready") : live.state == .connecting ? "Connecting…" : live.userSpeaking ? "Hearing you" : "Listening"
        }
    }
    private var color: Color {
        if agent.approval != nil { return .orange }
        return agent.phase == .idle ? (live.state == .off ? .secondary : .red) : .green
    }
}
