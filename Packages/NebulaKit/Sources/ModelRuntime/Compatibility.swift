import AgentCore
import Foundation

/// The parts of a model's config.json that decide whether it can run here.
public struct ModelConfigFile: Hashable, Sendable {
    public let architecture: String
    public let hasVision: Bool
    public let quantizationBits: Int?
    public let maxContext: Int?
    public let cacheBytesPerToken: Int?

    public init(data: Data) throws {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data), let type = root["model_type"]?.stringValue else {
            throw AgentFailure(.invalidInput, "config.json has no model_type")
        }
        architecture = type
        hasVision = root["vision_config"]?.objectValue != nil
        quantizationBits = (root["quantization"] ?? root["quantization_config"])?["bits"]?.intValue
        let text = root["text_config"] ?? root
        maxContext = text["max_position_embeddings"]?.intValue
        cacheBytesPerToken = Self.cacheBytes(text)
    }

    /// Keys and values, two bytes each, for every layer that keeps a growing cache.
    private static func cacheBytes(_ config: JSONValue) -> Int? {
        guard let layers = config["num_hidden_layers"]?.intValue, let heads = config["num_attention_heads"]?.intValue, heads > 0 else {
            return nil
        }
        let keyHeads = config["num_key_value_heads"]?.intValue ?? heads
        guard let headSize = config["head_dim"]?.intValue ?? config["hidden_size"]?.intValue.map({ $0 / heads }) else { return nil }
        var growing = layers
        if let types = config["layer_types"]?.arrayValue?.compactMap(\.stringValue), types.count == layers {
            growing = types.filter { $0 != "linear_attention" }.count
        }
        growing -= min(growing, config["num_kv_shared_layers"]?.intValue ?? 0)
        return max(1, growing) * keyHeads * headSize * 2 * 2
    }
}

public struct MemoryEstimate: Hashable, Sendable {
    public let weights: Int64
    public let cache: Int64
    public let buffers: Int64
    public let vision: Int64
    public var total: Int64 { weights + cache + buffers + vision }

    /// Weights alone never tell the story: the cache grows with the context, and inference needs
    /// scratch buffers. The buffer share is a cautious allowance, not a measurement.
    public init(_ model: ModelDescriptor, contextTokens: Int, withImage: Bool = false) {
        guard !model.isSystemModel else {
            // iOS runs its own model in a separate process.
            (weights, cache, buffers, vision) = (0, 0, 0, 0)
            return
        }
        weights = model.downloadBytes
        cache = Int64(model.cacheBytesPerToken) * Int64(contextTokens)
        buffers = max(250_000_000, model.downloadBytes / 8)
        vision = withImage && model.capabilities.contains(.vision) ? 350_000_000 : 0
    }
}

public enum CompatibilityVerdict: Hashable, Sendable {
    case comfortable
    case tight
    case tooLarge
    case unsupportedArchitecture
    /// The simulator, or a platform where the amount of memory cannot be read.
    case unknown

    public var canRun: Bool { self == .comfortable || self == .tight || self == .unknown }
}

public struct CompatibilityChecker: Sendable {
    public init() {}

    /// `available` is what iOS still lets this app allocate, not the phone's total memory.
    public func verdict(_ model: ModelDescriptor, available: Int64?, contextTokens: Int = 4096, withImage: Bool = false) -> CompatibilityVerdict {
        if model.isSystemModel { return .comfortable }
        guard ModelCatalog.textArchitectures.union(ModelCatalog.visionArchitectures).contains(model.architecture) else {
            return .unsupportedArchitecture
        }
        guard let available, available > 0 else { return .unknown }
        let share = Double(MemoryEstimate(model, contextTokens: contextTokens, withImage: withImage).total) / Double(available)
        return share <= 0.75 ? .comfortable : share <= 0.92 ? .tight : .tooLarge
    }

    /// The longest context that keeps the model inside 85 % of the free memory.
    public func contextLimit(_ model: ModelDescriptor, available: Int64?, ceiling: Int) -> Int {
        let ceiling = min(ceiling, model.maxContext)
        guard !model.isSystemModel, let available, model.cacheBytesPerToken > 0 else { return ceiling }
        let fixed = MemoryEstimate(model, contextTokens: 0).total
        let room = Int64(Double(available) * 0.85) - fixed
        return max(512, min(ceiling, Int(room / Int64(model.cacheBytesPerToken))))
    }
}
