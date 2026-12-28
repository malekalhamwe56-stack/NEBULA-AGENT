import Foundation

public indirect enum SchemaType: Hashable, Sendable {
    case string
    case choice([String])
    case integer(ClosedRange<Int>?)
    case number
    case boolean
    case dateTime
    case url
    case array(SchemaType)
    case object(ObjectSchema)
    /// Any JSON. Only allowed for tool output that is passed through unchanged.
    case any
}

public struct SchemaField: Hashable, Sendable {
    public let name: String
    public let type: SchemaType
    public let summary: String
    public let isRequired: Bool

    public init(_ name: String, _ type: SchemaType, _ summary: String, required: Bool = true) {
        self.name = name
        self.type = type
        self.summary = summary
        self.isRequired = required
    }
}

public struct SchemaViolation: Error, Hashable, Sendable, CustomStringConvertible {
    public let path: String
    public let reason: String

    public init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }

    public var description: String { path.isEmpty ? reason : "\(path): \(reason)" }
}

public struct ObjectSchema: Hashable, Sendable {
    public let fields: [SchemaField]

    public init(_ fields: [SchemaField]) {
        self.fields = fields
    }

    public static let empty = ObjectSchema([])

    /// Rejects unknown keys, missing required keys and wrong types.
    public func validate(_ value: JSONValue, path: String = "") throws {
        guard let object = value.objectValue else {
            throw SchemaViolation(path: path, reason: "expected an object")
        }
        let known = Set(fields.map(\.name))
        if let extra = object.keys.sorted().first(where: { !known.contains($0) }) {
            throw SchemaViolation(path: join(path, extra), reason: "unknown field")
        }
        for field in fields {
            let fieldPath = join(path, field.name)
            guard let child = object[field.name], !child.isNull else {
                if field.isRequired { throw SchemaViolation(path: fieldPath, reason: "missing required field") }
                continue
            }
            try field.type.validate(child, path: fieldPath)
        }
    }

    public var requiredNames: [String] { fields.filter(\.isRequired).map(\.name) }

    /// JSON Schema form, shown to models and in the capability inspector.
    public var jsonSchema: JSONValue {
        var properties: [String: JSONValue] = [:]
        for field in fields {
            var schema = field.type.jsonSchema.objectValue ?? [:]
            schema["description"] = .string(field.summary)
            properties[field.name] = .object(schema)
        }
        return .object([
            "type": "object",
            "properties": .object(properties),
            "required": .array(requiredNames.map(JSONValue.string)),
            "additionalProperties": false,
        ])
    }

    private func join(_ path: String, _ name: String) -> String {
        path.isEmpty ? name : "\(path).\(name)"
    }
}

extension SchemaType {
    public func validate(_ value: JSONValue, path: String) throws {
        func fail(_ reason: String) -> SchemaViolation { SchemaViolation(path: path, reason: reason) }
        switch self {
        case .any:
            return
        case .string:
            guard value.stringValue != nil else { throw fail("expected text") }
        case .choice(let options):
            guard let text = value.stringValue, options.contains(text) else {
                throw fail("expected one of \(options.joined(separator: ", "))")
            }
        case .integer(let range):
            guard let number = value.intValue else { throw fail("expected a whole number") }
            if let range, !range.contains(number) {
                throw fail("expected \(range.lowerBound) to \(range.upperBound)")
            }
        case .number:
            guard value.doubleValue != nil else { throw fail("expected a number") }
        case .boolean:
            guard value.boolValue != nil else { throw fail("expected true or false") }
        case .dateTime:
            guard value.dateValue != nil else { throw fail("expected an ISO 8601 date") }
        case .url:
            guard let text = value.stringValue, let url = URL(string: text), url.scheme != nil else {
                throw fail("expected a full URL")
            }
        case .array(let element):
            guard let items = value.arrayValue else { throw fail("expected a list") }
            for (index, item) in items.enumerated() {
                try element.validate(item, path: "\(path).\(index)")
            }
        case .object(let schema):
            try schema.validate(value, path: path)
        }
    }

    public var jsonSchema: JSONValue {
        switch self {
        case .any: [:]
        case .string: ["type": "string"]
        case .choice(let options): ["type": "string", "enum": .array(options.map(JSONValue.string))]
        case .integer(let range):
            if let range {
                ["type": "integer", "minimum": .int(range.lowerBound), "maximum": .int(range.upperBound)]
            } else {
                ["type": "integer"]
            }
        case .number: ["type": "number"]
        case .boolean: ["type": "boolean"]
        case .dateTime: ["type": "string", "format": "date-time"]
        case .url: ["type": "string", "format": "uri"]
        case .array(let element): ["type": "array", "items": element.jsonSchema]
        case .object(let schema): schema.jsonSchema
        }
    }
}
