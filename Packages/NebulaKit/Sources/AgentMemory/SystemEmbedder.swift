#if canImport(NaturalLanguage) && os(iOS)
import AgentCore
import Foundation
import NaturalLanguage

/// Sentence vectors from the language models built into iOS. Used only after the person turns on
/// search by meaning, because iOS may have to download the model first.
public actor SystemEmbedder: EmbeddingProviding {
    private var models: [CommandLanguage: NLContextualEmbedding] = [:]
    private var isEnabled = false

    public init() {}

    public func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled { models = [:] }
    }

    /// Asks iOS for the models. Returns the languages that are ready.
    public func requestAssets() async -> [CommandLanguage] {
        var ready: [CommandLanguage] = []
        for language in [CommandLanguage.arabic, .english] {
            guard let model = NLContextualEmbedding(language: Self.system(language)) else { continue }
            if !model.hasAvailableAssets { _ = try? await model.requestAssets() }
            if model.hasAvailableAssets { ready.append(language) }
        }
        return ready
    }

    public func embed(_ text: String) async -> (vector: [Float], model: String)? {
        guard isEnabled, !text.isEmpty else { return nil }
        let language = LanguageDetector.detect(text).reply
        guard let model = loaded(language), let result = try? model.embeddingResult(for: text, language: Self.system(language)) else { return nil }
        var sum = [Double](repeating: 0, count: model.dimension)
        var count = 0.0
        result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
            for index in vector.indices where index < sum.count { sum[index] += vector[index] }
            count += 1
            return true
        }
        guard count > 0 else { return nil }
        return (sum.map { Float($0 / count) }, model.modelIdentifier)
    }

    private func loaded(_ language: CommandLanguage) -> NLContextualEmbedding? {
        if let model = models[language] { return model }
        guard let model = NLContextualEmbedding(language: Self.system(language)), model.hasAvailableAssets, (try? model.load()) != nil else { return nil }
        models[language] = model
        return model
    }

    private static func system(_ language: CommandLanguage) -> NLLanguage { language == .arabic ? .arabic : .english }
}
#endif
