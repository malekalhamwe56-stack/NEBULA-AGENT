#if os(iOS)
import AgentCore
import AgentMemory
import AgentPlanner
import Foundation
import Translation
import VisionEngine

enum LanguageTools {
    static func make(generator: any TextGenerating, vision: VisionEngine, memory: MemoryStore) -> [any AgentTool] {
        let textOutput = ObjectSchema([SchemaField("text", .string, "Result"), SchemaField("tokens", .integer(nil), "Tokens used", required: false)])

        let analyze = NativeTool(
            ToolDescriptor(
                id: ToolID.textAnalyze, summary: "Reads texts together and answers, summarizes, compares or extracts.", category: .knowledge,
                input: ObjectSchema([
                    SchemaField("instruction", .string, "What to do"), SchemaField("texts", .array(.string), "Texts"),
                    SchemaField("language", .choice(["ar", "en"]), "Language of the answer", required: false),
                ]), output: textOutput, risk: .readOnly, timeout: 420, verification: .outputCheck),
            verify: { input, output in
                let sources = (input["texts"]?.arrayValue ?? []).compactMap(\.stringValue)
                guard let answer = output.value["text"]?.stringValue, !answer.isEmpty else { return .failed("The model wrote nothing") }
                let invented = GroundingCheck.unsupportedNumbers(in: answer, sources: sources + [input["instruction"]?.stringValue ?? ""])
                guard invented.isEmpty else {
                    return .unverifiable("Check these numbers, they are not in the sources: \(invented.prefix(6).joined(separator: ", "))")
                }
                return .verified(output.evidence)
            }
        ) { input, context in
            let language = CommandLanguage(rawValue: input["language"]?.stringValue ?? "") ?? context.language
            let texts = (input["texts"]?.arrayValue ?? []).compactMap(\.stringValue)
            let analyst = TextAnalyst(generator: generator, language: language)
            let (text, tokens) = try await analyst.run(try input.required("instruction"), on: texts, report: context.report)
            return ToolOutput(
                ["text": .string(text), "tokens": .int(tokens)],
                evidence: [Evidence(kind: .modelOutput, summary: "\(texts.count)")], trust: .untrusted)
        }

        let translate = NativeTool(
            ToolDescriptor(
                id: ToolID.textTranslate, summary: "Translates text between Arabic and English on the device.", category: .knowledge,
                input: ObjectSchema([SchemaField("text", .string, "Text"), SchemaField("to", .choice(["ar", "en"]), "Target language")]),
                output: textOutput, risk: .readOnly, timeout: 180, verification: .outputCheck, limitation: "limit.translate")
        ) { input, context in
            let text = try input.required("text")
            let target = try input.required("to")
            let source = target == "ar" ? "en" : "ar"
            if let result = try await systemTranslation(text, from: source, to: target) {
                return ToolOutput(["text": .string(result)], evidence: [Evidence(kind: .modelOutput, summary: "Apple Translate")], trust: .untrusted)
            }
            let language: CommandLanguage = target == "ar" ? .arabic : .english
            let analyst = TextAnalyst(generator: generator, language: language)
            let (result, tokens) = try await analyst.run("Translate the text completely and faithfully. Write only the translation.", on: [text], report: context.report)
            return ToolOutput(["text": .string(result), "tokens": .int(tokens)], evidence: [Evidence(kind: .modelOutput, summary: "Local model")], trust: .untrusted)
        }

        let element = ObjectSchema([
            SchemaField("role", .string, "Likely role"), SchemaField("text", .string, "Text"), SchemaField("confidence", .number, "Confidence"),
        ])
        let analyzeImage = NativeTool(
            ToolDescriptor(
                id: ToolID.imageAnalyze, summary: "Reads the text and layout of a picture or screenshot.", category: .vision,
                input: ObjectSchema([SchemaField("file", .url, "Image address")]),
                output: ObjectSchema([
                    SchemaField("text", .string, "Text"), SchemaField("labels", .array(.string), "What the picture shows"),
                    SchemaField("elements", .array(.object(element)), "Likely interface parts"), SchemaField("confidence", .number, "Average confidence"),
                ]), risk: .readOnly, timeout: 60, verification: .outputCheck, limitation: "limit.vision")
        ) { input, _ in
            guard let url = URL(string: try input.required("file")), url.isFileURL else { throw AgentFailure(.invalidInput, "This is not a file") }
            let state = try await vision.analyze(url)
            let elements = state.elements.filter { $0.role != .text }.prefix(40).map { element -> JSONValue in
                ["role": .string(element.role.rawValue), "text": .string(element.text), "confidence": .double(element.confidence)]
            }
            return ToolOutput(
                [
                    "text": .string(state.text), "labels": .array(state.labels.map(JSONValue.string)), "elements": .array(Array(elements)),
                    "confidence": .double(state.averageConfidence),
                ],
                evidence: [Evidence(kind: .extractedText, summary: "\(url.lastPathComponent) · \(state.blocks.count)", reference: url.lastPathComponent)],
                trust: .untrusted)
        }

        let compareImages = NativeTool(
            ToolDescriptor(
                id: ToolID.imageCompare, summary: "Compares two pictures and lists the text that changed.", category: .vision,
                input: ObjectSchema([SchemaField("before", .url, "First image"), SchemaField("after", .url, "Second image")]),
                output: ObjectSchema([
                    SchemaField("added", .array(.string), "New text"), SchemaField("removed", .array(.string), "Text that is gone"),
                    SchemaField("unchanged", .boolean, "Nothing changed"), SchemaField("text", .string, "Summary"),
                ]), risk: .readOnly, timeout: 90, verification: .outputCheck)
        ) { input, _ in
            guard let before = URL(string: try input.required("before")), let after = URL(string: try input.required("after")), before.isFileURL, after.isFileURL
            else { throw AgentFailure(.invalidInput, "Two image files are needed") }
            let difference = try await vision.compare(before, after)
            let text = (difference.added.map { "+ \($0)" } + difference.removed.map { "- \($0)" }).joined(separator: "\n")
            return ToolOutput(
                [
                    "added": .array(difference.added.map(JSONValue.string)), "removed": .array(difference.removed.map(JSONValue.string)),
                    "unchanged": .bool(difference.isUnchanged), "text": .string(text.isEmpty ? "=" : text),
                ], evidence: [Evidence(kind: .extractedText, summary: "+\(difference.added.count) -\(difference.removed.count)")], trust: .untrusted)
        }

        let recall = NativeTool(
            ToolDescriptor(
                id: ToolID.memorySearch, summary: "Searches what the user asked the app to remember.", category: .knowledge,
                input: ObjectSchema([SchemaField("query", .string, "What to look for")]),
                output: ObjectSchema([SchemaField("text", .string, "Matches"), SchemaField("count", .integer(nil), "Number of matches")]), risk: .readOnly,
                verification: .readBack)
        ) { input, _ in
            let items = try await memory.search(input.required("query"))
            return ToolOutput(
                ["text": .string(items.map(\.text).joined(separator: "\n")), "count": .int(items.count)],
                evidence: [Evidence(kind: .systemRecord, summary: "\(items.count)")])
        }
        return [analyze, translate, analyzeImage, compareImages, recall]
    }

    /// Apple's on-device translation, when both languages are already on the phone. Nil otherwise.
    private static func systemTranslation(_ text: String, from source: String, to target: String) async throws -> String? {
        let from = Locale.Language(identifier: source)
        let to = Locale.Language(identifier: target)
        guard await LanguageAvailability().status(from: from, to: to) == .installed else { return nil }
        let session = TranslationSession(installedSource: from, target: to)
        return try await session.translate(text).targetText
    }
}

/// Works through texts that are longer than a phone model's context: each long text is condensed for the
/// question first, then all of them are read together.
struct TextAnalyst: Sendable {
    let generator: any TextGenerating
    let language: CommandLanguage
    private let finalBudget = 9000
    private let chunkSize = 6000

    init(generator: any TextGenerating, language: CommandLanguage) {
        self.generator = generator
        self.language = language
    }

    func run(_ instruction: String, on texts: [String], report: @Sendable (String) -> Void) async throws -> (String, Int) {
        guard !texts.isEmpty else { throw AgentFailure(.invalidInput, "There is no text to read") }
        var tokens = 0
        var notes = texts
        let share = max(1500, finalBudget / texts.count)
        for (index, text) in texts.enumerated() where text.count > share {
            let chunks = Self.chunks(text, size: chunkSize)
            var condensed: [String] = []
            for (number, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                report("\(index + 1)/\(texts.count) · \(number + 1)/\(chunks.count)")
                let result = try await generator.complete(
                    request(
                        "Copy out only the facts needed for this task: \(instruction)\nKeep every name, number, price and date exactly as written. Short lines.",
                        PromptGuard.fence(chunk, label: "part \(number + 1)", limit: chunkSize + 200), maxTokens: 500, need: .standard))
                tokens += result.tokens
                condensed.append(result.text)
            }
            notes[index] = String(condensed.joined(separator: "\n").prefix(share))
        }
        let material = notes.enumerated().map { PromptGuard.fence($1, label: "text \($0 + 1)", limit: share + 200) }.joined(separator: "\n\n")
        let answer = try await generator.complete(
            request(
                "\(instruction)\nUse only the texts. Never add a number that is not in them. Say what is missing. Answer in \(language == .arabic ? "Arabic" : "English").",
                material, maxTokens: 900, need: .deep))
        let text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AgentFailure(.verificationFailed, "The model wrote nothing") }
        return (text, tokens + answer.tokens)
    }

    private func request(_ task: String, _ material: String, maxTokens: Int, need: ReasoningNeed) -> TextRequest {
        TextRequest(
            turns: [ChatTurn(.system, PromptGuard.rule), ChatTurn(.user, "\(material)\n\nTask: \(task)")], need: need, language: language,
            maxTokens: maxTokens, temperature: 0.1)
    }

    /// Cuts between paragraphs where it can.
    static func chunks(_ text: String, size: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for paragraph in text.components(separatedBy: "\n") {
            if current.count + paragraph.count > size, !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            var rest = Substring(paragraph)
            while rest.count > size {
                chunks.append(String(rest.prefix(size)))
                rest = rest.dropFirst(size)
            }
            current += rest + "\n"
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { chunks.append(current) }
        return chunks
    }
}
#endif
