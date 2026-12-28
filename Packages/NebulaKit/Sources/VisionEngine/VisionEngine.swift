import AVFoundation
import AgentCore
import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Reads images the person chose. Everything here runs on the device, before any language model is asked.
public actor VisionEngine {
    private var cache: [String: ScreenState] = [:]

    public init() {}

    public struct Options: Hashable, Sendable {
        public var region: CGRect
        public var maxDimension: Int
        public var classifies: Bool

        /// `region` is 0...1 from the top left.
        public init(region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), maxDimension: Int = 2400, classifies: Bool = true) {
            self.region = region
            self.maxDimension = maxDimension
            self.classifies = classifies
        }
    }

    public func analyze(_ url: URL, options: Options = Options()) async throws -> ScreenState {
        let key = "\(url.path)|\(options)"
        if let known = cache[key] { return known }
        let state = try await analyze(Self.load(url, maxDimension: options.maxDimension), options: options)
        if cache.count > 12 { cache.removeAll() }
        cache[key] = state
        return state
    }

    public func analyze(_ image: CGImage, options: Options = Options()) async throws -> ScreenState {
        // Cropping first makes small text large enough to read and skips the rest of the picture.
        let region = options.region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixels = CGRect(
            x: region.minX * CGFloat(image.width), y: region.minY * CGFloat(image.height), width: region.width * CGFloat(image.width),
            height: region.height * CGFloat(image.height)
        ).integral
        guard !region.isEmpty, let cropped = image.cropping(to: pixels) else { throw AgentFailure(.invalidInput, "The selected area is empty") }

        var text = RecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = true
        text.automaticallyDetectsLanguage = true
        text.recognitionLanguages = Self.languages(supported: text.supportedRecognitionLanguages)
        var rectangles = DetectRectanglesRequest()
        rectangles.maximumObservations = 40
        rectangles.minimumSize = 0.05
        rectangles.minimumAspectRatio = 0.03

        let handler = ImageRequestHandler(cropped)
        let (observations, shapes) = try await handler.perform(text, rectangles)
        let labels = options.classifies ? try await Self.labels(handler) : []

        func onPage(_ box: NormalizedRect) -> CGRect {
            // Vision counts from the bottom left of the crop; the app counts from the top left of the page.
            let rect = box.cgRect
            return CGRect(
                x: region.minX + rect.minX * region.width, y: region.minY + (1 - rect.maxY) * region.height, width: rect.width * region.width,
                height: rect.height * region.height)
        }
        let blocks = observations.enumerated().compactMap { index, observation -> TextBlock? in
            guard let best = observation.topCandidates(1).first else { return nil }
            return TextBlock(id: index, text: best.string, box: onPage(observation.boundingBox), confidence: Double(best.confidence))
        }
        return ScreenState(blocks: blocks, shapes: shapes.map { onPage($0.boundingBox) }, labels: labels)
    }

    public func compare(_ before: URL, _ after: URL) async throws -> ScreenDifference {
        async let first = analyze(before)
        async let second = analyze(after)
        let request = GenerateImageFeaturePrintRequest()
        let a = try await request.perform(on: Self.load(before, maxDimension: 1024))
        let b = try await request.perform(on: Self.load(after, maxDimension: 1024))
        return try await ScreenDifference(before: first, after: second, visualDistance: Double(a.distance(to: b)))
    }

    /// Takes stills from a screen recording that the person made and imported. iOS lets no app watch
    /// the screen by itself, so this is how a longer flow is read.
    public func frames(from video: URL, count: Int = 6) async throws -> [CGImage] {
        let asset = AVURLAsset(url: video)
        let duration = try await asset.load(.duration).seconds
        guard duration > 0 else { throw AgentFailure(.invalidInput, "The recording is empty") }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        var frames: [CGImage] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            frames.append(try await generator.image(at: time).image)
        }
        return frames
    }

    public static func supportsArabic() -> Bool {
        RecognizeTextRequest().supportedRecognitionLanguages.contains { $0.languageCode == .arabic }
    }

    private static func languages(supported: [Locale.Language]) -> [Locale.Language] {
        let arabic = supported.filter { $0.languageCode == .arabic }
        let english = supported.filter { $0.languageCode == .english }.prefix(1)
        return arabic + english
    }

    private static func labels(_ handler: ImageRequestHandler) async throws -> [String] {
        try await handler.perform(ClassifyImageRequest()).filter { $0.confidence > 0.35 }.prefix(5).map(\.identifier)
    }

    /// Decodes at the needed size and turns the photo upright.
    public static func load(_ url: URL, maxDimension: Int) throws -> CGImage {
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        else { throw AgentFailure(.invalidInput, "The image could not be read") }
        return image
    }
}
