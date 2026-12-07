import Foundation

/// Snapshot of what this iPhone can do right now. Filled by the app from
/// SystemLanguageModel.default.availability, ProcessInfo (thermal, low power), NWPathMonitor,
/// LanguageAvailability (Translation) and the user's privacy settings.
public struct DeviceCapabilities: Sendable, Equatable {
    public enum ModelAvailability: Sendable, Equatable {
        case available
        case deviceNotEligible          // no Apple Intelligence hardware
        case notEnabled                 // eligible, user hasn't turned Apple Intelligence on
        case modelNotReady              // downloading / preparing
        case unavailable(String)
    }
    public enum Thermal: Int, Sendable, Comparable {
        case nominal, fair, serious, critical
        public static func < (a: Thermal, b: Thermal) -> Bool { a.rawValue < b.rawValue }
    }

    public var onDeviceModel: ModelAvailability
    public var onDeviceModelLanguages: Set<String>
    public var onDeviceContextTokens: Int
    public var embeddingLanguages: Set<String>          // NLEmbedding sentence embedding support
    public var translationPairsInstalled: Set<String>   // "en>hi"
    public var thermal: Thermal
    public var lowPowerMode: Bool
    public var batteryLevel: Double?                    // 0...1, nil if unknown
    public var isCharging: Bool
    public var networkAvailable: Bool
    public var networkExpensive: Bool                   // cellular / hotspot / Low Data Mode
    public var userAllowsPrivateCloudCompute: Bool       // opt-in, default false
    public var privateCloudComputeAvailable: Bool

    public init(onDeviceModel: ModelAvailability, onDeviceModelLanguages: Set<String> = [],
                onDeviceContextTokens: Int = 8192, embeddingLanguages: Set<String> = [],
                translationPairsInstalled: Set<String> = [], thermal: Thermal = .nominal,
                lowPowerMode: Bool = false, batteryLevel: Double? = nil, isCharging: Bool = false,
                networkAvailable: Bool = true, networkExpensive: Bool = false,
                userAllowsPrivateCloudCompute: Bool = false, privateCloudComputeAvailable: Bool = false) {
        self.onDeviceModel = onDeviceModel; self.onDeviceModelLanguages = onDeviceModelLanguages
        self.onDeviceContextTokens = onDeviceContextTokens; self.embeddingLanguages = embeddingLanguages
        self.translationPairsInstalled = translationPairsInstalled; self.thermal = thermal
        self.lowPowerMode = lowPowerMode; self.batteryLevel = batteryLevel; self.isCharging = isCharging
        self.networkAvailable = networkAvailable; self.networkExpensive = networkExpensive
        self.userAllowsPrivateCloudCompute = userAllowsPrivateCloudCompute
        self.privateCloudComputeAvailable = privateCloudComputeAvailable
    }
}

public enum AITask: Sendable, Equatable {
    case summarize(mode: SummaryMode, language: String, estimatedTokens: Int, interactive: Bool)
    case companionAnswer(language: String, estimatedTokens: Int)
    case translate(from: String, to: String)
    case embed(language: String)
    case backgroundEnrichment(language: String)      // topic refinement, claim tagging during refresh
}

public enum AIRoute: Sendable, Equatable {
    case onDeviceModel
    case privateCloudCompute
    case extractive                 // local algorithm, no generation
    case nativeTranslation           // Apple Translation framework, on-device
    case nativeEmbedding             // NLEmbedding / Core AI
    case lexical                     // token-based fallback (no embeddings)
    case cached                      // use a previously generated result
    case defer_                      // wait for better conditions (charging, cooler)
    case unavailable(reason: String) // tell the user plainly; never fake it
}

/// User-selectable operating modes (Settings > Intelligence). Explained in plain words in the AI status page.
public enum AIMode: String, Codable, CaseIterable, Sendable {
    case fullyLocal     // on-device only; Private Cloud Compute never used
    case automatic      // on-device first; PCC only if the user separately allowed it
    case enhanced       // on-device first; PCC allowed for tasks the device can't do
    case lowPower       // generation only when the user asks; background AI deferred
    case minimal        // card summaries are extractive; generation only in Ask AI and detail views on request
    case disabled       // no AI at all: publisher text, deterministic ranking, lexical search

    public var title: String {
        switch self {
        case .fullyLocal: "Only on this iPhone"
        case .automatic: "Automatic (recommended)"
        case .enhanced: "Allow Apple's private cloud"
        case .lowPower: "Save battery"
        case .minimal: "Light"
        case .disabled: "Off"
        }
    }

    public var explanation: String {
        switch self {
        case .fullyLocal: "Summaries are written on this iPhone and nothing is ever sent anywhere, not even to Apple."
        case .automatic: "Summaries are written on this iPhone. If it can't, you see key sentences from the articles instead."
        case .enhanced: "Same as Automatic, but long questions can use Apple's private cloud. Apple can't see or keep what you send."
        case .lowPower: "Summaries are only written when you open a story, to save battery."
        case .minimal: "Stories show key sentences taken straight from the articles. Summaries are only written when you ask."
        case .disabled: "No AI at all. You see each outlet's own headline and text."
        }
    }
}

/// Picks the best permitted way to run each AI task. Order of preference follows the product rule:
/// cached > on-device model > efficient local algorithm > opt-in Private Cloud Compute > honest "unavailable".
public struct AIRouter: Sendable {
    public init() {}

    public func route(_ task: AITask, caps original: DeviceCapabilities, mode: AIMode = .automatic,
                      hasCachedResult: Bool = false) -> AIRoute {
        var caps = original
        switch mode {
        case .fullyLocal: caps.userAllowsPrivateCloudCompute = false
        case .enhanced: caps.userAllowsPrivateCloudCompute = true
        case .lowPower: caps.lowPowerMode = true; caps.isCharging = false; caps.userAllowsPrivateCloudCompute = false
        case .automatic, .minimal: break
        case .disabled:
            switch task {
            case .summarize: return hasCachedResult ? .cached : .extractive
            case .companionAnswer: return .unavailable(reason: "AI is turned off. Turn it on in Settings > Intelligence.")
            case .translate: return .unavailable(reason: "Translation is off while AI is turned off.")
            case .embed, .backgroundEnrichment: return .lexical
            }
        }
        if mode == .minimal {
            switch task {
            case let .summarize(_, _, _, interactive) where !interactive: return hasCachedResult ? .cached : .extractive
            case .backgroundEnrichment: return .lexical
            default: break
            }
        }
        if hasCachedResult { return .cached }
        let constrained = caps.thermal >= .serious || (caps.lowPowerMode && !caps.isCharging)
            || ((caps.batteryLevel ?? 1) < 0.15 && !caps.isCharging)

        switch task {
        case let .summarize(_, language, tokens, interactive):
            if canUseOnDevice(caps, language: language, tokens: tokens) {
                if constrained && !interactive { return .extractive }      // background work never heats the phone
                if caps.thermal == .critical { return .extractive }
                return .onDeviceModel
            }
            if interactive, canUsePCC(caps) { return .privateCloudCompute }
            return .extractive

        case let .companionAnswer(language, tokens):
            if canUseOnDevice(caps, language: language, tokens: tokens), caps.thermal < .critical { return .onDeviceModel }
            if canUsePCC(caps) { return .privateCloudCompute }
            if case .available = caps.onDeviceModel, tokens > caps.onDeviceContextTokens {
                return .unavailable(reason: "This question needs more context than the on-device model can hold. Turn on Private Cloud Compute in Settings > Intelligence, or narrow the question.")
            }
            return .unavailable(reason: Self.reason(for: caps.onDeviceModel))

        case let .translate(from, to):
            if caps.translationPairsInstalled.contains("\(from)>\(to)") { return .nativeTranslation }
            // Translation framework can download language assets with user consent; needs network once.
            if caps.networkAvailable { return .nativeTranslation }
            return .unavailable(reason: "Download the \(to) language in Settings > Intelligence > Translation while online.")

        case let .embed(language):
            return caps.embeddingLanguages.contains(language) ? .nativeEmbedding : .lexical

        case let .backgroundEnrichment(language):
            guard canUseOnDevice(caps, language: language, tokens: 1500) else { return .lexical }
            if constrained || caps.thermal >= .fair && !caps.isCharging { return .defer_ }
            return .onDeviceModel
        }
    }

    func canUseOnDevice(_ caps: DeviceCapabilities, language: String, tokens: Int) -> Bool {
        guard case .available = caps.onDeviceModel else { return false }
        guard caps.onDeviceModelLanguages.contains(language) else { return false }
        // Leave ~25% of the context for instructions + output.
        return tokens <= Int(Double(caps.onDeviceContextTokens) * 0.75)
    }

    func canUsePCC(_ caps: DeviceCapabilities) -> Bool {
        caps.userAllowsPrivateCloudCompute && caps.privateCloudComputeAvailable && caps.networkAvailable
    }

    static func reason(for availability: DeviceCapabilities.ModelAvailability) -> String {
        switch availability {
        case .available: "The on-device model can't answer this in your language yet."
        case .deviceNotEligible: "Ask AI needs an iPhone with Apple Intelligence. Summaries, search and briefings still work on this iPhone."
        case .notEnabled: "Turn on Apple Intelligence in the Settings app to use Ask AI."
        case .modelNotReady: "Apple Intelligence is still getting ready on this iPhone. Try again shortly."
        case .unavailable(let why): "Ask AI is unavailable: \(why)"
        }
    }
}
