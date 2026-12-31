import AVFAudio
import Foundation
import Speech

/// Whoever writes down what the owner says.
protocol CallEars: AnyObject {
    /// Whether opening it again could help.
    var mayRetry: Bool { get }
    func open() async throws
    /// 16 kHz mono Int16.
    func send(_ sound: Data)
    /// Nil when it was closed on purpose.
    func next() async throws -> RouterEars.Words?
    func close()
}
extension RouterEars: CallEars {}

/// Apple's speech recognition, on this phone. It never says when a sentence is
/// over, so a pause decides that here.
final class PhoneEars: CallEars, @unchecked Sendable {
    let mayRetry = true
    /// Seconds of quiet after which the owner has finished.
    static let pause = 0.65
    /// The same after "Tap Done" or "Scroll down", where nothing is missing.
    static let brief = 0.45
    private static func complete(_ words: String) -> Bool {
        let words = ArabicWords.english(words) ?? words
        return switch Direct.read(words, calculator: false) {
        case .tap, .set, .page: true
        case .sum, .keys: false
        case nil: PhoneMove.instant(words).map { !$0.contains { if case .open = $0 { true } else if case .page = $0 { true } else { $0.types } } } ?? false
        }
    }
    private let english = SpokenTongue.code == .english
    private let lock = NSLock()
    private var analyzer: SpeechAnalyzer?
    private var format: AVAudioFormat?, converter: AVAudioConverter?
    private var sound: AsyncStream<AnalyzerInput>.Continuation?
    private let words: AsyncThrowingStream<RouterEars.Words, Error>, report: AsyncThrowingStream<RouterEars.Words, Error>.Continuation
    private var reader: Task<Void, Never>?, clock: Task<Void, Never>?
    /// What is certain and what may still change, since the last sentence ended.
    private var settled = "", loose = ""
    private var looseEnd = 0.0
    private var textAt = 0.0, loudAt = 0.0, floor = 300.0
    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    init() { (words, report) = AsyncThrowingStream.makeStream() }

    /// Apple has two that write down speech. The newer one is better. The one
    /// behind the keyboard's microphone is for a language the first can't do,
    /// or whose files iOS lists but doesn't hand out, as some saw with Arabic.
    private enum Writer {
        case full(SpeechTranscriber), dictation(DictationTranscriber)
        var module: any SpeechModule {
            switch self {
            case .full(let one): one
            case .dictation(let one): one
            }
        }
    }
    private static func writers() async -> [Writer] {
        var found = [Writer]()
        func full(_ locale: Locale) -> Writer {
            .full(SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: []))
        }
        if SpeechTranscriber.isAvailable {
            for want in SpokenTongue.wanted {
                if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: want) { found.append(full(locale)); break }
            }
        }
        for want in SpokenTongue.wanted {
            if let locale = await DictationTranscriber.supportedLocale(equivalentTo: want) {
                found.append(.dictation(DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])))
                break
            }
        }
        // Better English than nothing, but not for someone who speaks Arabic to it.
        if found.isEmpty, SpokenTongue.code != .arabic, SpeechTranscriber.isAvailable { found.append(full(Locale(identifier: "en-US"))) }
        return found
    }
    /// The first one that works, with Apple's files for the language downloaded.
    private static func writer() async throws -> Writer {
        var trouble: Error?
        for writer in await writers() {
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [writer.module]) { try await request.downloadAndInstall() }
                return writer
            } catch {
                try Task.checkCancellation()
                MindLog.add("speech files: \(error)")
                trouble = error
            }
        }
        if let trouble { throw trouble }
        throw FlightFault.session(SpokenTongue.code == .arabic ? "This iPhone can’t turn Arabic speech into text by itself." : "This iPhone can’t turn speech into text by itself.")
    }
    /// Downloads Apple's speech files for this language, if they aren't here yet.
    static func install() async throws { _ = try await writer() }

    /// iOS allows few of these at a time, so a new one waits for the last to be gone.
    private static let turn = NSLock()
    nonisolated(unsafe) private static var leaving: Task<Void, Never>?

    func open() async throws {
        await Self.turn.withLock { Self.leaving }?.value
        let writer = try await Self.writer()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [writer.module]),
              let own = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true) else {
            throw FlightFault.session("This iPhone can’t turn speech into text by itself.")
        }
        let analyzer = SpeechAnalyzer(modules: [writer.module], options: .init(priority: .userInitiated, modelRetention: .whileInUse))
        let (stream, sound) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(400))
        let converter = format == own ? nil : AVAudioConverter(from: own, to: format)
        lock.withLock { self.analyzer = analyzer; self.format = format; self.converter = converter; self.sound = sound }
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
        reader = Task { [weak self] in
            do {
                switch writer {
                case .full(let one):
                    for try await result in one.results { self?.heard(String(result.text.characters), until: result.range.end.seconds, final: result.isFinal) }
                case .dictation(let one):
                    for try await result in one.results { self?.heard(String(result.text.characters), until: result.range.end.seconds, final: result.isFinal) }
                }
                self?.report.finish()
            } catch { self?.report.finish(throwing: error) }
        }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, self.finished() else { continue }
                let guess = self.lock.withLock { Self.join(self.settled, self.loose) }
                // Its last guess becomes certain, usually within a tenth of a second.
                try? await analyzer.finalize(through: nil)
                let limit = Self.now + 0.35
                while !self.lock.withLock({ self.loose.isEmpty }), Self.now < limit { try? await Task.sleep(for: .milliseconds(15)) }
                self.close(guess)
            }
        }
    }

    private func heard(_ text: String, until end: Double, final: Bool) {
        let said: String = lock.withLock {
            if final, Self.letters(text) == 0, Self.letters(loose) > 0, looseEnd > end + 0.05 {
                // Certain only that it was quiet before the words it is still guessing.
            } else if final {
                // Now and then its last word on a sentence is only dots. The guess before was right.
                let lost = Self.letters(text) * 2 < Self.letters(loose) && looseEnd <= end + 0.05
                settled = Self.join(settled, lost ? loose : text)
                loose = ""
            } else { loose = text; looseEnd = end }
            let whole = Self.join(settled, loose)
            if !text.trimmingCharacters(in: .whitespaces).isEmpty { textAt = Self.now }
            return whole
        }
        if !said.isEmpty { report.yield(.init(text: said, final: false, finished: 0)) }
    }
    private static func letters(_ text: String) -> Int { text.count { $0.isLetter || $0.isNumber } }
    private static func join(_ a: String, _ b: String) -> String {
        let a = a.trimmingCharacters(in: .whitespacesAndNewlines), b = b.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? b : b.isEmpty ? a : a + " " + b
    }
    /// Quiet, or words that stopped changing while music goes on.
    private func finished() -> Bool {
        lock.withLock {
            guard !settled.isEmpty || !loose.isEmpty else { return false }
            let quiet = Self.now - loudAt, still = Self.now - textAt
            // "Open apple dot…" is still going on.
            let said = Self.join(settled, loose), more = english && OwnerWords.hangs(said) ? 1.1 : 0
            guard quiet >= Self.brief else { return still >= 1.4 + more }
            let pause = (english || ArabicWords.arabic(said)) && more == 0 && Self.complete(said) ? Self.brief : Self.pause
            return quiet >= pause + more && still >= 0.3 || still >= 1.4 + more
        }
    }
    private func close(_ guess: String) {
        let said: String = lock.withLock {
            defer { settled = ""; loose = "" }
            let whole = Self.join(settled, loose), best = OwnerWords.sure(whole, guess: guess)
            if OwnerWords.plain(whole) != OwnerWords.plain(guess) { MindLog.add("speech: first “\(guess)”, then “\(whole)”") }
            // Noise before a sentence turns into dots and commas.
            return String(best.drop { !$0.isLetter && !$0.isNumber })
        }
        if !said.isEmpty { report.yield(.init(text: said, final: true, finished: 1)) }
    }

    func send(_ data: Data) {
        let count = data.count / 2
        guard count > 0 else { return }
        let (format, converter, sound) = lock.withLock { (self.format, self.converter, self.sound) }
        guard let format, let sound, let own = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let piece = AVAudioPCMBuffer(pcmFormat: own, frameCapacity: AVAudioFrameCount(count)), let to = piece.int16ChannelData?[0] else { return }
        piece.frameLength = AVAudioFrameCount(count)
        var sum = 0.0
        data.withUnsafeBytes { raw in
            let from = raw.bindMemory(to: Int16.self)
            for i in 0..<count { to[i] = Int16(littleEndian: from[i]); sum += Double(to[i]) * Double(to[i]) }
        }
        let level = (sum / Double(count)).squareRoot()
        lock.withLock {
            // The room's own noise: falls at once, rises slowly.
            floor = min(max(level < floor ? level : floor * 1.01, 40), 2500)
            if level > max(floor * 2.6, 220) { loudAt = Self.now }
        }
        guard let converter else { sound.yield(AnalyzerInput(buffer: piece)); return }
        let room = AVAudioFrameCount(Double(count) * format.sampleRate / 16_000) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : piece
        }
        if out.frameLength > 0 { sound.yield(AnalyzerInput(buffer: out)) }
    }

    func next() async throws -> RouterEars.Words? {
        for try await said in words { return said }
        return nil
    }
    func close() {
        clock?.cancel()
        let (analyzer, sound) = lock.withLock { defer { self.analyzer = nil; self.sound = nil }; return (self.analyzer, self.sound) }
        sound?.finish()
        report.finish()
        reader?.cancel()
        guard let analyzer else { return }
        Self.turn.withLock {
            let before = Self.leaving
            Self.leaving = Task { await before?.value; await analyzer.cancelAndFinishNow() }
        }
    }
}
