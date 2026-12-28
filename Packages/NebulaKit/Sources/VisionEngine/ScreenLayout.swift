import AgentCore
import CoreGraphics
import Foundation

/// A recognized piece of text. Boxes are 0...1 with the origin at the top left.
public struct TextBlock: Hashable, Codable, Sendable, Identifiable {
    public let id: Int
    public let text: String
    public let box: CGRect
    public let confidence: Double

    public init(id: Int, text: String, box: CGRect, confidence: Double) {
        self.id = id
        self.text = text
        self.box = box
        self.confidence = confidence
    }
}

public struct ScreenElement: Hashable, Codable, Sendable, Identifiable {
    /// A guess from shape and position. The UI always calls it a guess.
    public enum Role: String, Codable, CaseIterable, Sendable { case title, button, field, listRow, text, statusBar }

    public let id: Int
    public let role: Role
    public let text: String
    public let box: CGRect
    public let confidence: Double
}

/// What one screenshot shows, in a form that rules and small models can use.
public struct ScreenState: Hashable, Codable, Sendable {
    public let blocks: [TextBlock]
    public let elements: [ScreenElement]
    /// Lines in reading order: right to left where the line is Arabic.
    public let lines: [String]
    public let language: CommandLanguage
    public let labels: [String]

    public var text: String { lines.joined(separator: "\n") }
    public var averageConfidence: Double { blocks.isEmpty ? 0 : blocks.map(\.confidence).reduce(0, +) / Double(blocks.count) }

    public init(blocks: [TextBlock], shapes: [CGRect] = [], labels: [String] = []) {
        self.blocks = blocks
        self.labels = labels
        lines = ScreenLayout.lines(blocks)
        elements = ScreenLayout.elements(blocks, shapes: shapes)
        language = LanguageDetector.detect(lines.joined(separator: " "))
    }
}

public struct ScreenDifference: Hashable, Codable, Sendable {
    public let added: [String]
    public let removed: [String]
    /// Distance between image feature prints; 0 means the same picture.
    public let visualDistance: Double

    public init(before: ScreenState, after: ScreenState, visualDistance: Double) {
        func key(_ line: String) -> String { TextNormalizer.words(line).joined(separator: " ") }
        let old = Set(before.lines.map(key))
        let new = Set(after.lines.map(key))
        added = after.lines.filter { !old.contains(key($0)) }
        removed = before.lines.filter { !new.contains(key($0)) }
        self.visualDistance = visualDistance
    }

    public var isUnchanged: Bool { added.isEmpty && removed.isEmpty && visualDistance < 0.08 }
}

public enum ScreenLayout {
    /// Groups blocks that share a line, then orders each line by the direction of its script.
    public static func lines(_ blocks: [TextBlock]) -> [String] {
        var rows: [[TextBlock]] = []
        for block in blocks.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let last = rows.last?.last, abs(last.box.midY - block.box.midY) < min(last.box.height, block.box.height) * 0.6 {
                rows[rows.count - 1].append(block)
            } else {
                rows.append([block])
            }
        }
        return rows.map { row in
            let isArabic = LanguageDetector.detect(row.map(\.text).joined(separator: " ")) != .english
            return row.sorted { isArabic ? $0.box.maxX > $1.box.maxX : $0.box.minX < $1.box.minX }.map(\.text).joined(separator: "  ")
        }
    }

    static func elements(_ blocks: [TextBlock], shapes: [CGRect]) -> [ScreenElement] {
        let heights = blocks.map(\.box.height).sorted()
        let typical = heights.isEmpty ? 0 : heights[heights.count / 2]
        return blocks.map { block in
            // The smallest shape around the text is its own background, not the card behind it.
            let frame = shapes.filter { $0.insetBy(dx: -0.01, dy: -0.01).contains(block.box) }.min { $0.width * $0.height < $1.width * $1.height }
            let role: ScreenElement.Role
            if block.box.maxY < 0.045 {
                role = .statusBar
            } else if let frame, frame.height < 0.09 {
                let isCentred = abs(frame.midX - block.box.midX) < frame.width * 0.12
                role = isCentred && block.text.count <= 28 ? .button : frame.width > 0.6 ? .field : .listRow
            } else if block.box.height > typical * 1.45, block.box.minY < 0.35 {
                role = .title
            } else {
                role = .text
            }
            return ScreenElement(id: block.id, role: role, text: block.text, box: frame ?? block.box, confidence: block.confidence)
        }
    }
}
