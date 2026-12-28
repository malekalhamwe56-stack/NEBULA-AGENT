import AgentCore
import CoreGraphics
import Foundation
import PDFKit
import UIKit
import UniformTypeIdentifiers

public struct ExtractedDocument: Hashable, Sendable {
    public let name: String
    public let text: String
    public let pages: Int
    /// Pages that had no text layer and were read with OCR.
    public let scannedPages: Int
}

/// Text from PDFs and plain files. Scanned pages go through OCR, one page at a time.
public struct DocumentReader: Sendable {
    private let vision: VisionEngine
    private let maxPages: Int

    public init(vision: VisionEngine, maxPages: Int = 60) {
        self.vision = vision
        self.maxPages = maxPages
    }

    public func read(_ url: URL, progress: @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> ExtractedDocument {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw AgentFailure(.notFound, "\(url.lastPathComponent) can no longer be opened")
        }
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true { return try await readPDF(url, progress) }
        let text = try readText(url)
        return ExtractedDocument(name: url.lastPathComponent, text: text, pages: 1, scannedPages: 0)
    }

    private func readText(_ url: URL) throws -> String {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size < 5_000_000 else { throw AgentFailure(.resourceExhausted, "\(url.lastPathComponent) is larger than 5 MB") }
        let data = try Data(contentsOf: url)
        if ["rtf", "html", "htm"].contains(url.pathExtension.lowercased()) {
            let kind: NSAttributedString.DocumentType = url.pathExtension.lowercased() == "rtf" ? .rtf : .plain
            if let text = try? NSAttributedString(data: data, options: [.documentType: kind], documentAttributes: nil).string { return text }
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: Self.windowsArabic)
        else { throw AgentFailure(.unsupported, "\(url.lastPathComponent) is not a text file or PDF") }
        return text
    }

    /// Older Arabic text files from Windows.
    private static let windowsArabic = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsArabic.rawValue)))

    private func readPDF(_ url: URL, _ progress: @Sendable (Int, Int) -> Void) async throws -> ExtractedDocument {
        guard let document = PDFDocument(url: url) else { throw AgentFailure(.invalidInput, "\(url.lastPathComponent) is damaged") }
        guard !document.isLocked else { throw AgentFailure(.permissionDenied, "\(url.lastPathComponent) needs a password") }
        let count = document.pageCount
        guard count <= maxPages else { throw AgentFailure(.resourceExhausted, "\(url.lastPathComponent) has \(count) pages; the limit is \(maxPages)") }
        var pages: [String] = []
        var scanned = 0
        for index in 0..<count {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { continue }
            var text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.count < 12, let image = Self.render(page) {
                text = try await vision.analyze(image, options: .init(classifies: false)).text
                scanned += 1
            }
            if !text.isEmpty { pages.append(text) }
            progress(index + 1, count)
        }
        guard !pages.isEmpty else { throw AgentFailure(.notFound, "No text was found in \(url.lastPathComponent)") }
        return ExtractedDocument(name: url.lastPathComponent, text: pages.joined(separator: "\n\n"), pages: count, scannedPages: scanned)
    }

    private static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = min(3, 2200 / max(bounds.width, bounds.height, 1))
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        guard
            let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }
}
