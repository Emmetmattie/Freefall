import SwiftUI
import Combine
import ServiceManagement
import AVFoundation
import MidairCore

struct SettingsView: View {
    @ObservedObject var store: Store
    let app: AppModel
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var screen = false
    @State private var access = false
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var unused: [Provider] { ProviderCatalog.templates.filter { t in !store.providers.contains { $0.id == t.id } } }

    var body: some View {
        Form {
            Section("Providers") {
                Text("Midair uses the top provider and rotates down the list when one runs out of credit. Each needs your own key — sign up yourself, free, and paste it in.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(Array(store.providers.enumerated()), id: \.element.id) { i, p in
                    ProviderRow(store: store, app: app, provider: p, isFirst: i == 0)
                }
                if !unused.isEmpty {
                    Menu("Add a provider") {
                        ForEach(unused) { t in
                            Button(t.name) { store.add(t); if let u = URL(string: t.signup) { NSWorkspace.shared.open(u) } }
                        }
                    }
                }
            }
            Section("Permissions") {
                permission("Screen Recording", "to see your screen. Reopen Midair after granting it.", screen, "Privacy_ScreenCapture") { CGRequestScreenCaptureAccess() }
                permission("Accessibility", "to click and type", access, "Privacy_Accessibility") {
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                }
                Text("Microphone is needed for live conversation, and Speech Recognition for “Jarvis”.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Security") { SecurityPicker(store: store) }
            Section("Behaviour") {
                Picker("Thinking (OpenAI)", selection: $store.effort) {
                    Text("None (fastest)").tag("none"); Text("Low").tag("low"); Text("Medium").tag("medium"); Text("High").tag("high")
                }
                Toggle("Fast mode on OpenAI (2x the price)", isOn: $store.fast)
                Picker("Pause and ask every", selection: $store.pauseEvery) {
                    Text("$0.50").tag(0.5); Text("$1").tag(1.0); Text("$5").tag(5.0); Text("Never").tag(0.0)
                }
                Picker("Action speed", selection: $store.speed) { ForEach(ActionSpeed.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Toggle("Show the buddy at the cursor", isOn: $store.buddy)
                Picker("Buddy style", selection: $store.buddyStyle) {
                    Text("Teardrop orb").tag("orb"); Text("Notch blob").tag("notch"); Text("Glowing cloud").tag("cloud"); Text("Cartoon guy").tag("cartoon")
                }
                Toggle("Show the typing bar when Midair starts or wakes", isOn: $store.typingBar)
                Text("Off: it stays out of the way and comes up only for approvals and problems. Your shortcut still opens it to type.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Web search (OpenAI)", isOn: $store.webSearch)
                Picker("Open with", selection: $store.hotkey) {
                    ForEach(Hotkey.choices.indices, id: \.self) { Text(Hotkey.choices[$0].name).tag($0) }
                }
                .onChange(of: store.hotkey) { app.registerHotkey() }
            }
            Section("Live conversation (voice is OpenAI-only)") {
                Toggle("Say “Jarvis” to start", isOn: $store.wakeWord)
                Toggle("Open Midair at login", isOn: $atLogin)
                    .onChange(of: atLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { atLogin = SMAppService.mainApp.status == .enabled }
                    }
                Text("Midair must be open to hear “Jarvis”. It listens for the name on your Mac only, with the microphone on the whole time.").font(.caption).foregroundStyle(.secondary)
                Picker("Voice model", selection: $store.voiceModel) { ForEach(VoiceModel.all) { Text($0.name).tag($0.id) } }
                Picker("Voice", selection: $store.voice) {
                    ForEach(Store.voices, id: \.self) { Text($0.capitalized).tag($0) }
                }
                Toggle("British AI-butler manner", isOn: $store.butler)
                Toggle("Watch my screen while we talk", isOn: $store.watchScreen)
                    .help("Sends a fresh screenshot each time you speak, so it knows what you're looking at.")
                Text("Your microphone audio goes to OpenAI while a conversation is on. It hangs up after 5 quiet minutes.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Your voice") {
                VoiceSection(store: store, app: app)
            }
            Section("Texting") {
                TextingView(store: store, app: app)
            }
            Section("Connections") {
                ConnectionsView(connections: app.connections)
            }
            Section("Memory") {
                MemoryView(memory: app.agent.memory)
            }
            Section("Custom instructions") {
                TextEditor(text: $store.custom).frame(height: 70).font(.body)
                Text("For example: use Apple Mail for email.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 680)
        .onAppear(perform: refresh)
        .onReceive(tick) { _ in refresh() }
    }

    private func permission(_ name: String, _ why: String, _ ok: Bool, _ pane: String, _ ask: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? .green : .secondary)
            VStack(alignment: .leading) { Text(name); Text(why).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            if !ok {
                Button("Grant") {
                    ask()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }
            }
        }
    }
    private func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        let now = AXIsProcessTrusted()
        if now != access { access = now; app.computer.watchUser() }
    }
}

struct ProviderRow: View {
    @ObservedObject var store: Store
    let app: AppModel
    let provider: Provider
    let isFirst: Bool
    @State private var key = ""
    @State private var status = ""
    @State private var model = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(provider.name).font(.headline)
                if isFirst { tag("Default", .accentColor) } else { tag("backup", .secondary) }
                if provider.free { tag("free", .green) }
                if !provider.isOpenAIComputerUse { tag("basic clicking", .orange) }
                Spacer()
                if !isFirst { Button("Make default") { store.move(from: [index], to: 0) }.font(.caption) }
                Button(role: .destructive) { store.remove(provider.id) } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Text(provider.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Model").foregroundStyle(.secondary)
                if provider.id == "openai" {
                    Picker("", selection: Binding(get: { provider.model }, set: { store.setModel(provider.id, $0) })) {
                        ForEach(ModelInfo.all) { Text($0.name).tag($0.id) }
                    }.labelsHidden()
                } else {
                    TextField("model", text: $model, onCommit: { store.setModel(provider.id, model) })
                        .onSubmit { store.setModel(provider.id, model) }
                }
            }
            if provider.needsKey {
                HStack {
                    SecureField("Key", text: $key, prompt: Text(provider.key.isEmpty ? "paste key" : "saved ✓"))
                    Button("Save & check") { save() }.disabled(key.isEmpty)
                    Link("Get a key", destination: URL(string: provider.signup)!).font(.caption)
                }
            } else {
                Text("No key needed — runs on this Mac.").font(.caption).foregroundStyle(.secondary)
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(status == "Works." ? .green : .red).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.vertical, 4)
        .onAppear { model = provider.model }
    }

    private var index: Int { store.providers.firstIndex { $0.id == provider.id } ?? 0 }
    private func tag(_ t: String, _ c: Color) -> some View {
        Text(t).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(c.opacity(0.18), in: Capsule()).foregroundStyle(c)
    }
    private func save() {
        store.setKey(provider.id, key)
        let saved = key; key = ""; status = "Checking…"
        guard let p = store.providers.first(where: { $0.id == provider.id }), let base = p.baseURL else { status = "Bad address."; return }
        Task {
            do {
                if p.backend == .responses { try await app.responsesClient.check(base: base, key: saved, model: p.model) }
                else { try await app.chatClient.check(base: base, key: saved) }
                status = "Works."
            } catch { status = (error as? APIError)?.message ?? error.localizedDescription }
        }
    }
}

/// Services Midair can use through MCP: a local program or a web address.
struct ConnectionsView: View {
    let connections: Connections
    @State private var rev = 0
    @State private var name = ""
    @State private var target = ""
    @State private var token = ""
    @State private var adding = false
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let _ = rev
        ForEach(connections.servers) { s in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.id).fontWeight(.medium)
                    Text(s.url ?? ([s.command ?? ""] + s.args).joined(separator: " ")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                let st = connections.status(s.id)
                Text(st).font(.caption).foregroundStyle(st.hasPrefix("Connected") ? .green : st.hasPrefix("Failed") || st.hasPrefix("Needs") ? .red : .secondary)
                    .lineLimit(2).frame(maxWidth: 180, alignment: .trailing).help(st)
                if s.url != nil, st == "Needs sign-in" || st.hasPrefix("Sign-in failed") {
                    Button("Sign In") {
                        Task.detached { await connections.signIn(s.id) { url in DispatchQueue.main.async { NSWorkspace.shared.open(url) } } }
                    }
                }
                Button { Task.detached { await connections.connect(s.id) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Reconnect")
                Button { connections.remove(s.id); rev += 1 } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Remove")
            }
        }
        if adding {
            TextField("Name (for example GitHub)", text: $name)
            TextField("Command or https address", text: $target, prompt: Text("npx -y @modelcontextprotocol/server-filesystem ~/Documents"))
            SecureField("Token (optional, for web addresses)", text: $token)
            HStack {
                Button("Cancel") { adding = false; name = ""; target = ""; token = "" }
                Spacer()
                Button("Connect") {
                    if let s = MCPServer.parse(name: name, target, token: token) {
                        Task.detached { await connections.add(s) }
                        adding = false; name = ""; target = ""; token = ""
                    }
                }.disabled(MCPServer.parse(name: name, target) == nil).keyboardShortcut(.defaultAction)
            }
        } else {
            Button("Add a Connection…") { adding = true }
        }
        Text("Any MCP server works: the same kind Claude uses. For web services, paste their MCP address and press Sign In; you sign in on their own page in your browser and the key is kept in your Keychain. Tools the service marks as read-only run freely on Balanced; others ask unless Full Access is on, and then nothing asks. Only add services you trust: a local one is a program running on your Mac. Super Secure turns them all off.")
            .font(.caption).foregroundStyle(.secondary)
            .onReceive(tick) { _ in rev += 1 }
    }
}

struct MemoryView: View {
    let memory: Memory
    @State private var facts: [String] = []
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        ForEach(facts, id: \.self) { f in
            HStack {
                Text(f); Spacer()
                Button { _ = memory.remove(f); facts = memory.facts } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Forget")
            }
        }
        Text(facts.isEmpty ? "Nothing yet. Say “Jarvis, remember that I take the 8:15 train”." : "Kept on this Mac, and sent to the AI with each request.")
            .font(.caption).foregroundStyle(.secondary)
            .onAppear { facts = memory.facts }
            .onReceive(tick) { _ in facts = memory.facts }
    }
}

struct TextingView: View {
    @ObservedObject var store: Store
    @ObservedObject var app: AppModel
    var body: some View {
        Toggle("Text it over iMessage", isOn: $store.texting)
        TextField("Your phone number or Apple ID email", text: $store.textOwner)
        if let p = app.textProblem {
            HStack {
                Text(p).font(.caption).foregroundStyle(.red)
                Spacer()
                if p.contains("Full Disk") {
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                }
            }
        }
        Text("Text yourself from your iPhone, starting with “Jarvis”, for example “Jarvis, download my boarding pass”. Only iMessages from this number or email count, never plain SMS, whose sender can be faked. Anyone holding your unlocked phone could use this. Super Secure turns it off. It texts back the result and asks for your yes or no when it needs one.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

struct VoiceSection: View {
    @ObservedObject var store: Store
    @ObservedObject var app: AppModel
    var body: some View {
        if !VoiceID.installed {
            Text("This needs a small voice model (7.9 MB, from Hugging Face). It runs on this Mac, and Midair checks the download before using it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Download Voice Model") { app.installVoiceModel() }.disabled(app.installingVoice)
                if app.installingVoice { ProgressView().controlSize(.small) }
            }
            if let p = app.installProblem { Text(p).foregroundStyle(.red) }
        } else {
            Toggle("Only answer my voice", isOn: $store.voiceLock).disabled(app.voiceProfile == nil)
            switch app.voiceStep {
            case .recording(let n, let line):
                VStack(alignment: .leading, spacing: 6) {
                    Text(n > 0 ? "Read this out loud (\(n) of \(AppModel.enrollLines.count + 4)):" : "Listening:").font(.caption).foregroundStyle(.secondary)
                    Text(line).font(.title3.weight(.medium))
                    HStack(spacing: 6) { PulseDot(color: .red, active: true); Text("Recording").font(.caption) }
                }
            case .working: ProgressView().controlSize(.small)
            case .done(let t): Text(t).foregroundStyle(.green)
            case .failed(let t): Text(t).foregroundStyle(.red)
            case .idle: EmptyView()
            }
            HStack {
                Button(app.voiceProfile == nil ? "Teach It My Voice…" : "Teach It Again…") { app.learnVoice() }
                if app.voiceProfile != nil {
                    Button("Test") { app.testVoice() }
                    Spacer()
                    Button("Forget My Voice", role: .destructive) { app.forgetVoice() }
                }
            }.disabled(busy)
            if let p = app.voiceProfile, p.quick == nil {
                Text("Press Teach It Again: it now also learns how you say “Jarvis” by itself, so a quick “Jarvis” works.").font(.callout).foregroundStyle(.orange)
            }
            Text("Takes about 30 seconds: you read three short lines, then say “Jarvis” four times. Your voiceprint stays on this Mac. With this on, “Jarvis” only wakes for you, and in a conversation it ignores other people. It can be fooled by a similar voice, so don't rely on it to keep someone out.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var busy: Bool {
        switch app.voiceStep { case .recording, .working: true; default: false }
    }
}
