import SwiftUI
import AVFoundation
import Speech
import MidairCore

/// First-run setup. Also in the menu as "Welcome & Setup…".
struct WelcomeView: View {
    @ObservedObject var store: Store
    @ObservedObject var app: AppModel
    @State private var page: Int
    @State private var screen = false
    @State private var access = false
    @State private var mic = false
    @State private var speech = false
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    static let pages = 6

    init(store: Store, app: AppModel, page: Int = 0) { self.store = store; self.app = app; _page = State(initialValue: page) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { content }
                    .padding(.horizontal, 44).padding(.top, 34).padding(.bottom, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("Back") { page -= 1 }.opacity(page > 0 ? 1 : 0).disabled(page == 0)
                Spacer()
                Text("Step \(page + 1) of \(Self.pages)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(page == Self.pages - 1 ? "Start Using Midair" : "Continue") {
                    if page == Self.pages - 1 { app.finishWelcome() } else { page += 1 }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 600, height: 600)
        .tint(Bloom.accent)
        .onAppear(perform: refresh)
        .onReceive(tick) { _ in refresh() }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case 0:
            VStack(spacing: 14) {
                NotchFace(mood: .hello, t: 0, level: 0, drop: 1, face: 1, notch: CGSize(width: 180, height: 33))
                    .frame(width: 260, height: 125).frame(maxWidth: .infinity)
                Text("Meet Midair").font(.largeTitle.weight(.bold)).frame(maxWidth: .infinity)
                Text("An AI that uses your Mac for you. Say “Jarvis” and ask.").font(.title3).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            point("eye", "What leaves your Mac", "While it works, screenshots, your requests, and files it opens go to the AI company whose key you add. During a voice chat, so does your microphone audio.")
            point("house", "What stays here", "Listening for “Jarvis”, your voiceprint, and your keys. Midair has no server and collects nothing.")
            point("exclamationmark.triangle", "Keep an eye on it", "AI makes mistakes, and a web page can try to trick it. Press Esc twice to stop it at any time.")
        case 1:
            title("Connect an AI", "Midair uses your own account, so you pay the AI company directly. Voice needs an OpenAI key.")
            ForEach(Array(store.providers.enumerated()), id: \.element.id) { i, p in ProviderRow(store: store, app: app, provider: p, isFirst: i == 0) }
            Text("Your key is kept in your Mac's Keychain. You can add free backup providers later in Settings.").font(.caption).foregroundStyle(.secondary)
        case 2:
            title("Let it see and click", "macOS asks you for each of these. Midair can't work without the first two.")
            permission("Screen Recording", "So it can see what's on screen. Reopen Midair after turning it on.", screen) {
                CGRequestScreenCaptureAccess(); pane("Privacy_ScreenCapture")
            }
            permission("Accessibility", "So it can click and type.", access) {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary); pane("Privacy_Accessibility")
            }
            permission("Microphone", "For “Jarvis” and voice chats.", mic) {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } } else { pane("Privacy_Microphone") }
            }
            permission("Speech Recognition", "To hear the word “Jarvis”, on this Mac only.", speech) {
                if SFSpeechRecognizer.authorizationStatus() == .notDetermined { SFSpeechRecognizer.requestAuthorization { _ in } } else { pane("Privacy_SpeechRecognition") }
            }
        case 3:
            title("How much can it do on its own?", "You can change this any time from the menu bar.")
            SecurityPicker(store: store)
        case 4:
            title("Teach it your voice", "Optional. Then “Jarvis” only answers you.")
            VStack(alignment: .leading, spacing: 12) { VoiceSection(store: store, app: app) }
            Text("This keeps out other people in the room. It isn't a password: a good recording of you could fool it.").font(.caption).foregroundStyle(.secondary)
        default:
            title("You're set", store.hasKey ? "Try one of these:" : "Add an AI key in step 2 before you start.")
            point("waveform", "Say “Jarvis, what's on my screen?”", "Or wiggle the pointer at the top centre of your screen to start talking.")
            point("keyboard", "Press \(Hotkey.choices[min(max(store.hotkey, 0), Hotkey.choices.count - 1)].name) to type instead", "Good when you can't talk out loud.")
            point("stop.circle", "Press Esc twice to stop", "Or push the pointer up into the face to end a voice chat.")
            Text("Security: \(store.security.name)").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func title(_ t: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t).font(.title.weight(.bold))
            Text(sub).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func point(_ icon: String, _ t: String, _ sub: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(t).fontWeight(.semibold)
                Text(sub).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func permission(_ name: String, _ why: String, _ ok: Bool, _ ask: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(ok ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) { Text(name).fontWeight(.semibold); Text(why).font(.callout).foregroundStyle(.secondary) }
            Spacer()
            if ok { Text("On").foregroundStyle(.secondary) } else { Button("Turn On…", action: ask) }
        }
    }
    private func pane(_ p: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p)")!) }
    private func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speech = SFSpeechRecognizer.authorizationStatus() == .authorized
        let now = AXIsProcessTrusted()
        if now != access { access = now; app.computer.watchUser() }
    }
}

/// The four levels. Full Access has to be confirmed.
struct SecurityPicker: View {
    @ObservedObject var store: Store
    @State private var confirm = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(SecurityLevel.allCases) { l in
                let on = store.security == l
                Button { if l == .full, !on { confirm = true } else { store.security = l } } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Bloom.accent : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l.name).fontWeight(.semibold)
                            Text(l.summary).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10).contentShape(Rectangle())
                    .background(on ? Bloom.accent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .alert("Turn on Full Access?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Turn On", role: .destructive) { store.security = .full }
        } message: {
            Text(fullAccessWarning)
        }
    }
}
