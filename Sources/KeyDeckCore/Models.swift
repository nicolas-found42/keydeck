import Foundation

public enum ProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case opencodeGo = "opencode-go"
    case openRouter = "openrouter"
    case zai = "zai"
    case mistral = "mistral"
    case minimax = "minimax"
    case firecrawl = "firecrawl"
    case ollamaCloud = "ollama-cloud"
    case groq = "groq"
    case metaMuse = "meta-muse"
    case tinyFish = "tinyfish"
    case keenable = "keenable"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .opencodeGo: "OpenCode Go"
        case .openRouter: "OpenRouter"
        case .zai: "Z.ai (GLM)"
        case .mistral: "Mistral Vibe"
        case .minimax: "MiniMax"
        case .firecrawl: "Firecrawl"
        case .ollamaCloud: "Ollama Cloud"
        case .groq: "Groq"
        case .metaMuse: "Meta Coding Plan"
        case .tinyFish: "TinyFish"
        case .keenable: "Keenable"
        case .custom: "Custom Provider"
        }
    }

    public var defaultPrimaryEnvVar: String {
        switch self {
        case .opencodeGo: "OPENCODE_API_KEY"
        case .openRouter: "OPENROUTER_API_KEY"
        case .zai: "ZAI_API_KEY"
        case .mistral: "MISTRAL_API_KEY"
        case .minimax: "MINIMAX_API_KEY"
        case .firecrawl: "FIRECRAWL_API_KEY"
        case .ollamaCloud: "OLLAMA_CLOUD_API_KEY"
        case .groq: "GROQ_API_KEY"
        case .metaMuse: "META_MUSE_API_KEY"
        case .tinyFish: "TINYFISH_API_KEY"
        case .keenable: "KEENABLE_API_KEY"
        case .custom: ""
        }
    }

    public var defaultSecondaryEnvVars: [String] {
        switch self {
        case .opencodeGo: ["OPENCODE_GO_API_KEY"]
        case .zai: ["GLM_API_KEY"]
        case .ollamaCloud: ["OLLAMA_API_KEY"]
        case .minimax: ["MINIMAX_CODING_API_KEY"]
        case .metaMuse: ["META_API_KEY"]
        default: []
        }
    }

    public var supportsLiveQuota: Bool {
        switch self {
        case .custom: false
        default: true
        }
    }

    public var supportsAutoSwap: Bool {
        switch self {
        case .opencodeGo, .zai, .mistral, .minimax, .firecrawl, .ollamaCloud: true
        case .openRouter, .groq, .metaMuse, .tinyFish, .keenable, .custom: false
        }
    }

    public var symbolName: String {
        switch self {
        case .opencodeGo: "bolt.fill"
        case .openRouter: "arrow.triangle.branch"
        case .zai: "sparkles"
        case .mistral: "wind"
        case .minimax: "waveform.path.ecg"
        case .firecrawl: "flame.fill"
        case .ollamaCloud: "cloud.fill"
        case .groq: "cpu.fill"
        case .metaMuse: "infinity"
        case .tinyFish: "fish.fill"
        case .keenable: "magnifyingglass"
        case .custom: "key.fill"
        }
    }
}

public struct AccountEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var label: String
    public var keyHint: String
    public var enabled: Bool
    public var createdAt: Date
    public var usageOnly: Bool?

    public var isUsageOnly: Bool { usageOnly == true }

    public init(
        id: UUID = UUID(),
        label: String,
        keyHint: String,
        enabled: Bool = true,
        createdAt: Date = Date(),
        usageOnly: Bool? = nil
    ) {
        self.id = id
        self.label = label
        self.keyHint = keyHint
        self.enabled = enabled
        self.createdAt = createdAt
        self.usageOnly = usageOnly
    }

    public static func makeHint(from rawKey: String) -> String {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 10 else {
            return String(repeating: "•", count: max(4, trimmed.count))
        }
        let prefix = trimmed.prefix(6)
        let suffix = trimmed.suffix(4)
        return "\(prefix)…\(suffix)"
    }
}

public struct ProviderConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var kind: ProviderKind
    public var name: String
    public var primaryEnvVar: String
    public var secondaryEnvVars: [String]
    public var exportNumberedSiblings: Bool
    public var autoSwapEnabled: Bool
    public var autoSwapThresholdPercent: Int
    public var accounts: [AccountEntry]
    public var activeAccountID: UUID?

    public init(
        id: UUID = UUID(),
        kind: ProviderKind,
        name: String? = nil,
        primaryEnvVar: String? = nil,
        secondaryEnvVars: [String]? = nil,
        exportNumberedSiblings: Bool? = nil,
        autoSwapEnabled: Bool? = nil,
        autoSwapThresholdPercent: Int = 99,
        accounts: [AccountEntry] = [],
        activeAccountID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name ?? kind.displayName
        self.primaryEnvVar = primaryEnvVar ?? kind.defaultPrimaryEnvVar
        self.secondaryEnvVars = secondaryEnvVars ?? kind.defaultSecondaryEnvVars
        self.exportNumberedSiblings = exportNumberedSiblings ?? (kind == .opencodeGo)
        self.autoSwapEnabled = autoSwapEnabled ?? (kind == .opencodeGo)
        self.autoSwapThresholdPercent = autoSwapThresholdPercent
        self.accounts = accounts
        self.activeAccountID = activeAccountID ?? accounts.first(where: { !$0.isUsageOnly })?.id
    }

    public var isHuggingFace: Bool { kind == .custom && primaryEnvVar == "HF_TOKEN" }

    public var activeAccount: AccountEntry? {
        if let activeAccountID,
           let match = accounts.first(where: { $0.id == activeAccountID && !$0.isUsageOnly }) {
            return match
        }
        return accounts.first { $0.enabled && !$0.isUsageOnly } ?? accounts.first { !$0.isUsageOnly }
    }

    public static func defaultProviders() -> [ProviderConfig] {
        [
            ProviderConfig(
                kind: .opencodeGo,
                exportNumberedSiblings: true,
                autoSwapEnabled: true,
                autoSwapThresholdPercent: 99
            ),
            ProviderConfig(kind: .openRouter),
            ProviderConfig(kind: .zai),
            ProviderConfig(kind: .mistral),
            ProviderConfig(kind: .minimax),
        ]
    }
}

public enum AccountHealth: String, Codable, Sendable {
    case ok
    case warning
    case rateLimited
    case error
    case unverified
}

public struct QuotaWindow: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var usedPercent: Double
    public var resetsAt: Date?
    public var detailText: String?
    public var isRateLimited: Bool
    public var countsForAutoSwap: Bool

    public var remainingPercent: Double {
        max(0, min(100, 100 - usedPercent))
    }

    public init(
        id: String,
        label: String,
        usedPercent: Double,
        resetsAt: Date? = nil,
        detailText: String? = nil,
        isRateLimited: Bool = false,
        countsForAutoSwap: Bool = true
    ) {
        self.id = id
        self.label = label
        self.usedPercent = max(0, min(100, usedPercent))
        self.resetsAt = resetsAt
        self.detailText = detailText
        self.isRateLimited = isRateLimited
        self.countsForAutoSwap = countsForAutoSwap
    }
}

public struct UsageSnapshot: Codable, Hashable, Sendable {
    public var accountID: UUID
    public var fetchedAt: Date
    public var windows: [QuotaWindow]
    public var creditsSummary: String?
    public var wallet: WalletBalance?
    public var groqModels: [GroqModel]?
    public var balanceDollars: Double?
    public var status: AccountHealth
    public var errorMessage: String?

    public init(
        accountID: UUID,
        fetchedAt: Date = Date(),
        windows: [QuotaWindow] = [],
        creditsSummary: String? = nil,
        balanceDollars: Double? = nil,
        status: AccountHealth = .ok,
        errorMessage: String? = nil
    ) {
        self.accountID = accountID
        self.fetchedAt = fetchedAt
        self.windows = windows
        self.creditsSummary = creditsSummary
        self.balanceDollars = balanceDollars
        self.status = status
        self.errorMessage = errorMessage
    }

    public var peakSwapPercent: Double {
        windows
            .filter(\.countsForAutoSwap)
            .map(\.usedPercent)
            .max() ?? 0
    }

    public func isExhausted(thresholdPercent: Int) -> Bool {
        if status == .rateLimited { return true }
        return windows.contains { window in
            window.countsForAutoSwap && (window.isRateLimited || window.usedPercent >= Double(thresholdPercent))
        }
    }
}

public struct AppManifest: Codable, Sendable {
    public var version: Int
    public var providers: [ProviderConfig]
    public var refreshIntervalSeconds: Int
    public var autoSyncEnv: Bool

    public init(
        version: Int = 1,
        providers: [ProviderConfig] = ProviderConfig.defaultProviders(),
        refreshIntervalSeconds: Int = 600,
        autoSyncEnv: Bool = true
    ) {
        self.version = version
        self.providers = providers
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.autoSyncEnv = autoSyncEnv
    }
}

public struct ShadowingWarning: Identifiable, Hashable, Sendable {
    public var id: String { "\(sourcePath):\(variableName)" }
    public var sourcePath: String
    public var variableName: String
    public var description: String

    public var inspectionSkipped: Bool

    public init(sourcePath: String, variableName: String, description: String, inspectionSkipped: Bool = false) {
        self.inspectionSkipped = inspectionSkipped
        self.sourcePath = sourcePath
        self.variableName = variableName
        self.description = description
    }
}

public struct DiscoveredEnvKey: Identifiable, Hashable, Sendable {
    public let id = UUID().uuidString
    public var source: String
    public var envVar: String
    public var value: String
    public var suggestedKind: ProviderKind
    public var suggestedName: String

    public init(envVar: String, value: String, suggestedKind: ProviderKind, suggestedName: String, source: String = "Environment") {
        self.source = source
        self.envVar = envVar
        self.value = value
        self.suggestedKind = suggestedKind
        self.suggestedName = suggestedName
    }
}
