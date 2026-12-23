import Foundation

public enum Backend: String, Codable { case responses, chat }

/// One place the app can send requests. The user adds their own key for each.
/// Prices are USD per million tokens; free tiers are left at 0 so the meter
/// shows what you'd pay if you outgrew them.
public struct Provider: Codable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var base: String
    public var model: String
    public var backend: Backend
    public var inputUSD: Double
    public var cachedUSD: Double
    public var outputUSD: Double
    public var signup: String
    public var note: String
    public var key: String = ""   // held in memory only; persisted in the Keychain, not in defaults

    enum CodingKeys: String, CodingKey { case id, name, base, model, backend, inputUSD, cachedUSD, outputUSD, signup, note }

    public init(id: String, name: String, base: String, model: String, backend: Backend,
                inputUSD: Double = 0, cachedUSD: Double = 0, outputUSD: Double = 0,
                signup: String = "", note: String = "", key: String = "") {
        self.id = id; self.name = name; self.base = base; self.model = model; self.backend = backend
        self.inputUSD = inputUSD; self.cachedUSD = cachedUSD; self.outputUSD = outputUSD
        self.signup = signup; self.note = note; self.key = key
    }

    public var baseURL: URL? { URL(string: base.hasSuffix("/") ? String(base.dropLast()) : base) }
    public var isOpenAIComputerUse: Bool { backend == .responses }
    public var needsKey: Bool { base != ProviderCatalog.ollamaBase }
    public var free: Bool { inputUSD == 0 && outputUSD == 0 }

    public func cost(_ u: Usage, fast: Bool) -> Double {
        let plain = max(0, u.input - u.cached - u.cacheWrite)
        let usd = (Double(plain) * inputUSD + Double(u.cacheWrite) * inputUSD * 1.25
                   + Double(u.cached) * cachedUSD + Double(u.output) * outputUSD) / 1_000_000
        return (fast && backend == .responses) ? usd * 2 : usd
    }
}

/// Known providers with real free tiers (or, for OpenAI, the paid computer-use
/// path). These are templates; the user picks one, signs up themselves, and
/// pastes in their own key. Prices checked 2026-12-21; cached prices for Astra and GPT-6 Luna are not published and are estimated at a tenth of input.
public enum ProviderCatalog {
    public static let ollamaBase = "http://localhost:11434/v1"

    public static let templates: [Provider] = [
        Provider(id: "openai", name: "OpenAI", base: "https://api.openai.com/v1", model: "gpt-6.1-terra",
                 backend: .responses, inputUSD: 1, cachedUSD: 0.05, outputUSD: 5,
                 signup: "https://platform.openai.com/api-keys",
                 note: "Paid, but the sharpest at clicking the right spot. Needs credit on the account."),
        Provider(id: "gemini", name: "Google Gemini", base: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash",
                 backend: .chat, signup: "https://aistudio.google.com/apikey",
                 note: "Free tier, and it can see the screen. Best free choice for driving the Mac."),
        Provider(id: "groq", name: "Groq", base: "https://api.groq.com/openai/v1", model: "meta-llama/llama-4-scout-17b-16e-instruct",
                 backend: .chat, signup: "https://console.groq.com/keys",
                 note: "Free and very fast. Vision model, but less precise at clicking."),
        Provider(id: "openrouter", name: "OpenRouter", base: "https://openrouter.ai/api/v1", model: "openai/gpt-6.1-terra",
                 backend: .chat, inputUSD: 1, cachedUSD: 0.1, outputUSD: 5, signup: "https://openrouter.ai/keys",
                 note: "One key for many models. Any model that takes images works; free ones come and go. The cost meter assumes GPT-6.1 Terra's price."),
        Provider(id: "ollama", name: "Ollama (on this Mac)", base: ollamaBase, model: "llama3.2-vision",
                 backend: .chat, signup: "https://ollama.com/download",
                 note: "Runs a model locally. No key, no cost, fully private, but needs a capable vision model and a strong Mac."),
    ]

    public static func template(_ id: String) -> Provider? { templates.first { $0.id == id } }
    /// Models a provider has since withdrawn, and what to use instead.
    public static let retired = ["google/gemini-2.0-flash-exp:free": "openai/gpt-6.1-terra"]
    public static var defaults: [Provider] { [template("openai")!] }
}

/// The OpenAI models offered in the provider editor.
public struct ModelInfo: Identifiable, Hashable {
    public let id: String, name: String
    public let input: Double, cached: Double, output: Double
    public static let all = [
        ModelInfo(id: "gpt-6.1-terra", name: "GPT-6.1 Terra (fast, cheapest)", input: 1, cached: 0.05, output: 5),
        ModelInfo(id: "gpt-6.2-sol", name: "GPT-6.2 Sol (smarter, ~2x price)", input: 2, cached: 0.10, output: 10),
        ModelInfo(id: "gpt-6.3-astra", name: "GPT-6.3 Astra (smartest, ~8x price)", input: 8, cached: 0.80, output: 40),
        ModelInfo(id: "gpt-6-luna", name: "GPT-6 Luna (quickest, cheapest, less careful)", input: 0.10, cached: 0.01, output: 0.50),
        ModelInfo(id: "gpt-5.6-sol", name: "GPT-5.6 Sol", input: 5, cached: 0.50, output: 30),
        ModelInfo(id: "gpt-5.6-terra", name: "GPT-5.6 Terra", input: 2, cached: 0.20, output: 12),
        ModelInfo(id: "gpt-5.6-luna", name: "GPT-5.6 Luna", input: 0.20, cached: 0.02, output: 1.20),
    ]
    public static func find(_ id: String) -> ModelInfo { all.first { $0.id == id } ?? all[0] }
}
