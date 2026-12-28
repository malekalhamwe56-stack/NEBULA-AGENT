#if os(iOS)
import AgentCore
import AgentPlanner
import Foundation
import PDFKit
import UIKit
import VisionEngine

/// The app's own folder in Files. The agent writes and deletes only here.
public struct ReportFolder: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static var standard: ReportFolder {
        ReportFolder(url: URL.documentsDirectory.appending(path: "Reports"))
    }

    public func files() -> [URL] {
        let found = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
        return (found ?? []).sorted { Self.date($0) > Self.date($1) }
    }

    /// Nil for any name that would leave the folder.
    func file(named name: String) -> URL? {
        guard !name.isEmpty, !name.contains("/"), name != "..", name != "." else { return nil }
        return url.appending(path: name)
    }

    static func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }

    func freeName(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r")
        let base = title.components(separatedBy: forbidden).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).prefix(60)
        let name = base.isEmpty ? "Report" : String(base)
        var candidate = "\(name).pdf"
        var number = 2
        while FileManager.default.fileExists(atPath: url.appending(path: candidate).path) {
            candidate = "\(name) \(number).pdf"
            number += 1
        }
        return candidate
    }
}

enum DocumentTools {
    static func make(reader: DocumentReader, folder: ReportFolder) -> [any AgentTool] {
        let extract = NativeTool(
            ToolDescriptor(
                id: ToolID.documentExtract, summary: "Reads the text of a PDF or text file, with OCR for scanned pages.", category: .documents,
                input: ObjectSchema([SchemaField("file", .url, "File address")]),
                output: ObjectSchema([
                    SchemaField("text", .string, "Text"), SchemaField("name", .string, "File name"), SchemaField("pages", .integer(nil), "Pages"),
                    SchemaField("scanned_pages", .integer(nil), "Pages read with OCR"),
                ]), risk: .readOnly, timeout: 240, verification: .outputCheck)
        ) { input, context in
            guard let url = URL(string: try input.required("file")), url.isFileURL else { throw AgentFailure(.invalidInput, "This is not a file") }
            let document = try await reader.read(url) { page, count in context.report("\(page)/\(count)") }
            return ToolOutput(
                [
                    "text": .string(document.text), "name": .string(document.name), "pages": .int(document.pages),
                    "scanned_pages": .int(document.scannedPages),
                ],
                evidence: [Evidence(kind: .extractedText, summary: "\(document.name) · \(document.pages) · \(document.text.count)", reference: document.name)],
                trust: .untrusted)
        }

        let save = NativeTool(
            ToolDescriptor(
                id: ToolID.reportSave, summary: "Saves text as a PDF report in the app's folder in Files.", category: .documents,
                input: ObjectSchema([
                    SchemaField("title", .string, "Title"), SchemaField("content", .string, "Text"),
                    SchemaField("sources", .array(.string), "Sources", required: false),
                ]),
                output: ObjectSchema([SchemaField("file", .string, "File name"), SchemaField("pages", .integer(nil), "Pages")]), risk: .reversible,
                cancellation: .afterCurrentCall, verification: .readBack, isIdempotent: false),
            verify: { _, output in
                guard let name = output.value["file"]?.stringValue, let url = folder.file(named: name), let document = PDFDocument(url: url),
                    document.pageCount > 0
                else { return .failed("The report file cannot be opened") }
                return .verified([Evidence(kind: .fileOnDisk, summary: "\(name) · \(document.pageCount)", reference: name)])
            }
        ) { input, _ in
            let title = try input.required("title")
            let content = try input.required("content")
            let sources = (input["sources"]?.arrayValue ?? []).compactMap(\.stringValue)
            try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
            let name = folder.freeName(title)
            let (data, pages) = await ReportRenderer.render(title: title, content: content, sources: sources)
            try data.write(to: folder.url.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return ToolOutput(["file": .string(name), "pages": .int(pages)], evidence: [Evidence(kind: .fileOnDisk, summary: name, reference: name)])
        }

        let list = NativeTool(
            ToolDescriptor(
                id: ToolID.filesList, summary: "Lists the reports in the app's folder.", category: .documents, input: .empty,
                output: ObjectSchema([SchemaField("files", .array(.string), "Names"), SchemaField("count", .integer(nil), "Number of files")]),
                risk: .readOnly, verification: .readBack)
        ) { _, _ in
            let names = folder.files().map(\.lastPathComponent)
            return ToolOutput(
                ["files": .array(names.map(JSONValue.string)), "count": .int(names.count)], evidence: [Evidence(kind: .fileOnDisk, summary: "\(names.count)")])
        }

        let delete = NativeTool(
            ToolDescriptor(
                id: ToolID.filesDelete, summary: "Deletes one report from the app's folder. Always asks first.", category: .documents,
                input: ObjectSchema([SchemaField("name", .string, "File name")]), output: ObjectSchema([SchemaField("name", .string, "File name")]),
                risk: .sensitive, cancellation: .afterCurrentCall, verification: .readBack, isIdempotent: true, limitation: "limit.files"),
            verify: { input, _ in
                guard let name = input["name"]?.stringValue, let url = folder.file(named: name) else { return .failed("Not a file name") }
                return FileManager.default.fileExists(atPath: url.path)
                    ? .failed("The file is still there") : .verified([Evidence(kind: .fileOnDisk, summary: name, reference: name)])
            }
        ) { input, _ in
            let name = try input.required("name")
            guard let url = folder.file(named: name), FileManager.default.fileExists(atPath: url.path) else {
                throw AgentFailure(.notFound, "There is no report called \(name)")
            }
            try FileManager.default.removeItem(at: url)
            return ToolOutput(["name": .string(name)])
        }
        return [extract, save, list, delete]
    }
}

/// Lays text out over A4 pages, right to left for Arabic. Reads the light Markdown that models write.
@MainActor
enum ReportRenderer {
    static func render(title: String, content: String, sources: [String]) -> (Data, Int) {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let isArabic = LanguageDetector.detect(content) != .english
        let storage = NSTextStorage(attributedString: attributed(title: title, content: content, sources: sources, isArabic: isArabic))
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let area = page.insetBy(dx: 56, dy: 64)
        var ranges: [NSRange] = []
        // One text container per page until every glyph has a place.
        repeat {
            let container = NSTextContainer(size: area.size)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            let range = layout.glyphRange(for: container)
            if range.length == 0 { break }
            ranges.append(range)
        } while ranges.last.map(NSMaxRange) ?? 0 < layout.numberOfGlyphs
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            for (index, range) in ranges.enumerated() {
                context.beginPage()
                layout.drawGlyphs(forGlyphRange: range, at: area.origin)
                let number = NSAttributedString(
                    string: (index + 1).formatted(), attributes: [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor.gray])
                number.draw(at: CGPoint(x: page.midX - number.size().width / 2, y: page.maxY - 40))
            }
        }
        return (data, ranges.count)
    }

    private static func attributed(title: String, content: String, sources: [String], isArabic: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        func add(_ text: String, size: CGFloat, weight: UIFont.Weight, color: UIColor = .black, after: CGFloat) {
            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = isArabic ? .rightToLeft : .leftToRight
            style.alignment = .natural
            style.paragraphSpacing = after
            style.lineSpacing = 3
            result.append(
                NSAttributedString(
                    string: text + "\n", attributes: [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style]))
        }
        add(title, size: 24, weight: .bold, after: 4)
        let locale = Locale(identifier: isArabic ? "ar" : "en")
        add(Date().formatted(.dateTime.day().month(.wide).year().locale(locale)), size: 11, weight: .regular, color: .darkGray, after: 18)
        for line in content.components(separatedBy: .newlines) {
            let plain = line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            if plain.isEmpty { continue }
            if plain.hasPrefix("#") {
                add(plain.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces), size: 16, weight: .semibold, after: 6)
            } else if plain.hasPrefix("- ") || plain.hasPrefix("* ") {
                add("•  " + plain.dropFirst(2), size: 12, weight: .regular, after: 4)
            } else if plain.allSatisfy({ "|-: ".contains($0) }) {
                continue
            } else {
                add(plain.hasPrefix("|") ? plain.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "   ·   ") : plain, size: 12, weight: .regular, after: 8)
            }
        }
        if !sources.isEmpty {
            add(isArabic ? "المصادر" : "Sources", size: 13, weight: .semibold, after: 4)
            for source in sources { add("•  " + source, size: 10, weight: .regular, color: .darkGray, after: 2) }
        }
        return result
    }
}
#endif
