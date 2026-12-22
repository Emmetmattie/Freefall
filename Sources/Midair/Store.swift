import Foundation
import Security
import Combine
import MidairCore

enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Midair", kSecAttrAccount as String: account]
    }
    static func load(_ account: String) -> String? {
        if let k = read(query(account)) { return k }
        // Saved before the app was renamed from Freefall: move it over.
        var old = query(account); old[kSecAttrService as String] = "Freefall"
        guard let k = read(old) else { return nil }
        if save(account, k) { SecItemDelete(old as CFDictionary) }
        return k
    }
    private static func read(_ base: [String: Any]) -> String? {
        var q = base; q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    @discardableResult static func save(_ account: String, _ key: String) -> Bool {
        SecItemDelete(query(account) as CFDictionary)
        if key.isEmpty { return true }
        var q = query(account); q[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

enum ActionSpeed: String, CaseIterable {
    case deliberate = "Deliberate", balanced = "Balanced", fast = "Fast"
    var glide: Double { switch self { case .deliberate: 0.35; case .balanced: 0.12; case .fast: 0 } }
    var gap: Double { switch self { case .deliberate: 0.25; case .balanced: 0.06; case .fast: 0.02 } }
    var settle: Double { switch self { case .deliberate: 0.6; case .balanced: 0.3; case .fast: 0.12 } }
}

final class Store: ObservableObject {
    private let d = UserDefaults.standard
    /// Providers in priority order; the app uses the first with a key and rotates down the list.
    @Published private(set) var providers: [Provider] = []
    @Published var hasKey = false
    @Published var hasOpenAIKey = false
    @Published var effort: String { didSet { d.set(effort, forKey: "effort") } }
    @Published var fast: Bool { didSet { d.set(fast, forKey: "fast") } }
    @Published var speed: ActionSpeed { didSet { d.set(speed.rawValue, forKey: "speed") } }
    @Published var security: SecurityLevel { didSet { d.set(security.rawValue, forKey: "security") } }
    /// The old Full Access switch was on. It kept some prompts; the new one keeps none.
    var oldFullAccess: Bool { didSet { d.removeObject(forKey: "fullAccess"); d.set(security.rawValue, forKey: "security") } }
    @Published var onboarded: Bool { didSet { d.set(onboarded, forKey: "onboarded") } }
    @Published var buddy: Bool { didSet { d.set(buddy, forKey: "buddy") } }
    @Published var typingBar: Bool { didSet { d.set(typingBar, forKey: "typingBar") } }
    @Published var webSearch: Bool { didSet { d.set(webSearch, forKey: "webSearch") } }
    @Published var texting: Bool { didSet { d.set(texting, forKey: "texting") } }
    @Published var textOwner: String { didSet { d.set(textOwner, forKey: "textOwner") } }
    /// Speak in the manner of a refined British AI butler.
    @Published var butler: Bool { didSet { d.set(butler, forKey: "butler") } }
    /// Show the voice the screen every time you speak.
    @Published var watchScreen: Bool { didSet { d.set(watchScreen, forKey: "watchScreen") } }
    @Published var voiceLock: Bool { didSet { d.set(voiceLock, forKey: "voiceLock") } }
    @Published var buddyStyle: String { didSet { d.set(buddyStyle, forKey: "buddyStyle") } }
    @Published var voiceModel: String { didSet { d.set(voiceModel, forKey: "voiceModel") } }
    @Published var wakeWord: Bool { didSet { d.set(wakeWord, forKey: "wakeWord") } }
    @Published var voice: String { didSet { d.set(voice, forKey: "voice") } }
    @Published var custom: String { didSet { d.set(custom, forKey: "custom") } }
    @Published var pauseEvery: Double { didSet { d.set(pauseEvery, forKey: "pauseEvery") } }
    @Published var hotkey: Int { didSet { d.set(hotkey, forKey: "hotkey") } }

    static let voices = ["cedar", "marin", "alloy", "ash", "ballad", "coral", "echo", "sage", "shimmer", "verse"]

    init() {
        d.register(defaults: ["effort": "low", "speed": "Balanced", "voiceModel": "gpt-realtime-2.1-mini", "voice": "cedar", "wakeWord": true, "buddy": true, "typingBar": true, "webSearch": true, "buddyStyle": "notch", "butler": true, "watchScreen": true, "pauseEvery": 1.0])
        effort = d.string(forKey: "effort")!
        fast = d.bool(forKey: "fast")
        speed = ActionSpeed(rawValue: d.string(forKey: "speed")!) ?? .balanced
        // Before there were levels, there were two switches. New people start on Balanced.
        security = d.string(forKey: "security").flatMap(SecurityLevel.init(rawValue:))
            ?? (d.bool(forKey: "approveEverything") ? .ask : .balanced)
        onboarded = d.bool(forKey: "onboarded")
        oldFullAccess = d.bool(forKey: "fullAccess") && d.string(forKey: "security") == nil
        buddy = d.bool(forKey: "buddy")
        typingBar = d.bool(forKey: "typingBar")
        webSearch = d.bool(forKey: "webSearch")
        buddyStyle = d.string(forKey: "buddyStyle") ?? "notch"
        texting = d.bool(forKey: "texting")
        voiceLock = d.bool(forKey: "voiceLock")
        watchScreen = d.bool(forKey: "watchScreen")
        butler = d.bool(forKey: "butler")
        textOwner = d.string(forKey: "textOwner") ?? ""
        voiceModel = d.string(forKey: "voiceModel")!
        wakeWord = d.bool(forKey: "wakeWord")
        voice = d.string(forKey: "voice")!
        custom = d.string(forKey: "custom") ?? ""
        pauseEvery = d.double(forKey: "pauseEvery")
        hotkey = d.integer(forKey: "hotkey")
        load()
    }

    private func load() {
        var configs: [Provider] = []
        if let data = d.data(forKey: "providers"), let saved = try? JSONDecoder().decode([Provider].self, from: data) {
            // A known provider's key only ever goes to that provider's own address.
            configs = saved.map { var p = $0; if let t = ProviderCatalog.template(p.id) { p.base = t.base }
                if let next = ProviderCatalog.retired[p.model], let t = ProviderCatalog.template(p.id), t.model == next {
                    p.model = next; p.inputUSD = t.inputUSD; p.cachedUSD = t.cachedUSD; p.outputUSD = t.outputUSD
                }
                return p }
        } else {
            configs = ProviderCatalog.defaults
        }
        // Keys live in the Keychain, never in defaults.
        providers = configs.map { var p = $0; p.key = Keychain.load("key-\($0.id)") ?? ""; return p }
        // One-time migration from the single-key version.
        if let old = Keychain.load("openai-api-key"), !old.isEmpty,
           let i = providers.firstIndex(where: { $0.id == "openai" }), providers[i].key.isEmpty {
            providers[i].key = old
            Keychain.save("key-openai", old)
            Keychain.save("openai-api-key", "")
        }
        refreshFlags()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(providers) { d.set(data, forKey: "providers") }
        refreshFlags()
    }
    private func refreshFlags() {
        hasKey = providers.contains { !$0.needsKey || !$0.key.isEmpty }
        hasOpenAIKey = providers.contains { $0.backend == .responses && !$0.key.isEmpty }
    }

    var openAIKey: String? { providers.first { $0.backend == .responses && !$0.key.isEmpty }?.key }

    func add(_ template: Provider) {
        guard !providers.contains(where: { $0.id == template.id }) else { return }
        providers.append(template)
        persist()
    }
    func remove(_ id: String) {
        providers.removeAll { $0.id == id }
        Keychain.save("key-\(id)", "")
        persist()
    }
    func move(from: IndexSet, to: Int) { providers.move(fromOffsets: from, toOffset: to); persist() }
    func setKey(_ id: String, _ key: String) {
        guard let i = providers.firstIndex(where: { $0.id == id }) else { return }
        let t = key.trimmingCharacters(in: .whitespacesAndNewlines)
        providers[i].key = t
        Keychain.save("key-\(id)", t)
        refreshFlags()
    }
    func setModel(_ id: String, _ model: String) {
        guard let i = providers.firstIndex(where: { $0.id == id }) else { return }
        providers[i].model = model
        if id == "openai" { let m = ModelInfo.find(model); providers[i].inputUSD = m.input; providers[i].cachedUSD = m.cached; providers[i].outputUSD = m.output }
        persist()
    }

    static let butlerStyle = """
        Speaking style: a composed, quick-witted British AI butler. Refined British (RP) accent, calm and \
        unhurried, warm but understated, with the occasional dry, gentle joke. Keep replies short and crisp. \
        Confirm tasks briefly ("Right away." "Done."). Never claim to be a real person or film character.
        """
    var liveInstructions: String { butler ? Self.butlerStyle + (custom.isEmpty ? "" : "\n\n" + custom) : custom }

    var agentSettings: AgentSettings {
        var s = AgentSettings()
        s.providers = providers
        s.effort = effort; s.fast = fast
        s.lockedDown = security == .locked
        s.approveEverything = security == .ask || security == .locked
        s.fullAccess = security == .full
        s.webSearch = webSearch && !s.lockedDown
        s.sourceDir = Bundle.main.object(forInfoDictionaryKey: "MidairSource") as? String; s.customInstructions = custom; s.pauseEveryUSD = pauseEvery
        return s
    }
}
