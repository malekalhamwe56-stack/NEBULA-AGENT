import AgentCore
import Foundation

public enum ModelTier: String, Codable, CaseIterable, Comparable, Sendable {
    case fast, balanced, quality

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (lhs: ModelTier, rhs: ModelTier) -> Bool { lhs.rank < rhs.rank }
}

public enum ModelCapability: String, Codable, CaseIterable, Sendable {
    case text, vision, toolPlanning, reasoning
}

public enum BackendID: String, Codable, Sendable { case mlx, foundationModels, mock }

public struct ModelDescriptor: Hashable, Codable, Sendable, Identifiable {
    /// The Hugging Face repository, or `local/…` for an imported model.
    public let id: String
    public var name: String
    public var family: String
    public var publisher: String
    public var backend: BackendID
    /// `model_type` from config.json. The MLX backend refuses anything it has no code for.
    public var architecture: String
    public var tier: ModelTier
    public var capabilities: Set<ModelCapability>
    public var speaksArabic: Bool
    public var license: String
    public var licenseURL: URL?
    public var quantization: String
    public var downloadBytes: Int64
    /// Attention cache growth per context token. An estimate until config.json has been read.
    public var cacheBytesPerToken: Int
    public var maxContext: Int

    public init(
        id: String, name: String, family: String, publisher: String, backend: BackendID = .mlx, architecture: String, tier: ModelTier,
        capabilities: Set<ModelCapability>, speaksArabic: Bool, license: String, licenseURL: URL? = nil, quantization: String,
        downloadBytes: Int64, cacheBytesPerToken: Int, maxContext: Int
    ) {
        self.id = id
        self.name = name
        self.family = family
        self.publisher = publisher
        self.backend = backend
        self.architecture = architecture
        self.tier = tier
        self.capabilities = capabilities
        self.speaksArabic = speaksArabic
        self.license = license
        self.licenseURL = licenseURL
        self.quantization = quantization
        self.downloadBytes = downloadBytes
        self.cacheBytesPerToken = cacheBytesPerToken
        self.maxContext = maxContext
    }

    public var isSystemModel: Bool { backend == .foundationModels }
    public var pageURL: URL? { isSystemModel || id.hasPrefix("local/") ? nil : URL(string: "https://huggingface.co/\(id)") }
    /// A folder name that cannot climb out of the models folder.
    public var folderName: String { id.map { $0.isLetter || $0.isNumber || "-_.".contains($0) ? $0 : "~" }.reduce("") { $0 + String($1) } }
}

/// Models chosen for a phone with 8 GB of memory. Sizes, licences and architectures were read from the
/// model pages and config files; see docs/MODELS.md for the dates and what was left out.
public enum ModelCatalog {
    private static let apache = URL(string: "https://www.apache.org/licenses/LICENSE-2.0")

    public static let models: [ModelDescriptor] = [
        ModelDescriptor(
            id: "mlx-community/Qwen3-1.7B-4bit", name: "Qwen3 1.7B", family: "Qwen", publisher: "Alibaba Qwen", architecture: "qwen3",
            tier: .fast, capabilities: [.text, .toolPlanning, .reasoning], speaksArabic: true, license: "Apache 2.0", licenseURL: apache,
            quantization: "4-bit", downloadBytes: 984_015_687, cacheBytesPerToken: 114_688, maxContext: 40_960),
        ModelDescriptor(
            id: "mlx-community/Qwen3.5-2B-4bit", name: "Qwen3.5 2B", family: "Qwen", publisher: "Alibaba Qwen", architecture: "qwen3_5",
            tier: .balanced, capabilities: [.text, .vision, .toolPlanning, .reasoning], speaksArabic: true, license: "Apache 2.0",
            licenseURL: apache, quantization: "4-bit", downloadBytes: 1_720_000_000, cacheBytesPerToken: 12_288, maxContext: 262_144),
        ModelDescriptor(
            id: "mlx-community/Qwen3-4B-4bit", name: "Qwen3 4B", family: "Qwen", publisher: "Alibaba Qwen", architecture: "qwen3",
            tier: .quality, capabilities: [.text, .toolPlanning, .reasoning], speaksArabic: true, license: "Apache 2.0", licenseURL: apache,
            quantization: "4-bit", downloadBytes: 2_278_971_402, cacheBytesPerToken: 147_456, maxContext: 40_960),
        ModelDescriptor(
            id: "mlx-community/Ministral-3-3B-Instruct-2512-4bit", name: "Ministral 3 3B", family: "Mistral", publisher: "Mistral AI",
            architecture: "mistral3", tier: .quality, capabilities: [.text, .vision, .toolPlanning], speaksArabic: true,
            license: "Apache 2.0", licenseURL: apache, quantization: "4-bit", downloadBytes: 2_750_000_000, cacheBytesPerToken: 106_496,
            maxContext: 262_144),
        ModelDescriptor(
            id: "mlx-community/gemma-4-e2b-it-4bit", name: "Gemma 4 E2B", family: "Gemma", publisher: "Google", architecture: "gemma4",
            tier: .quality, capabilities: [.text, .vision, .toolPlanning, .reasoning], speaksArabic: true, license: "Gemma",
            licenseURL: URL(string: "https://ai.google.dev/gemma/terms"), quantization: "4-bit", downloadBytes: 3_550_000_000,
            cacheBytesPerToken: 18_432, maxContext: 131_072),
        ModelDescriptor(
            id: "mlx-community/Llama-3.2-3B-Instruct-4bit", name: "Llama 3.2 3B", family: "Llama", publisher: "Meta", architecture: "llama",
            tier: .balanced, capabilities: [.text, .toolPlanning], speaksArabic: false, license: "Llama 3.2 Community",
            licenseURL: URL(string: "https://www.llama.com/llama3_2/license/"), quantization: "4-bit", downloadBytes: 1_810_000_000,
            cacheBytesPerToken: 114_688, maxContext: 131_072),
    ]

    /// The model that ships with iOS. It needs Apple Intelligence, which has no Arabic.
    public static let system = ModelDescriptor(
        id: "system/foundation-models", name: "Apple Foundation Model", family: "Apple", publisher: "Apple", backend: .foundationModels,
        architecture: "system", tier: .fast, capabilities: [.text, .toolPlanning], speaksArabic: false, license: "iOS", quantization: "—",
        downloadBytes: 0, cacheBytesPerToken: 0, maxContext: 4096)

    /// Architectures that the pinned mlx-swift-lm release can load, limited to the families listed in docs/MODELS.md.
    public static let textArchitectures: Set<String> = [
        "llama", "mistral", "mistral3", "qwen2", "qwen3", "qwen3_5", "qwen3_5_text", "qwen3_8", "qwen3_8_text", "gemma2", "gemma3",
        "gemma3_text", "gemma3n", "gemma4", "gemma4_text", "phi3", "smollm3", "granite", "lfm2", "lfm3",
    ]
    public static let visionArchitectures: Set<String> = [
        "qwen2_vl", "qwen2_5_vl", "qwen3_vl", "qwen3_5", "qwen3_8", "gemma3", "gemma4", "mistral3", "smolvlm", "lfm2_vl", "lfm3_vl",
    ]
}
