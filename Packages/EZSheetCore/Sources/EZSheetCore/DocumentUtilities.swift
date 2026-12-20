import Foundation
import CryptoKit

public enum ParserInfo {
    public static let version = "1.0.0"
    public static let schemaVersion = 1
}

public extension Data {
    var sha256Hex: String {
        SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }
}

public extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var sha256Hex: String {
        Data(utf8).sha256Hex
    }

    func normalizedForSearch() -> String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "ru_RU"))
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "Ё", with: "е")
            .lowercased()
    }
}

public enum CanonicalJSON {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    public static func string<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encode(value), as: UTF8.self)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

public extension InlineSpan {
    static func plain(_ text: String) -> InlineSpan { InlineSpan(text: text) }
}

public extension Array where Element == InlineSpan {
    var plainText: String { map(\.text).joined() }

    func merged() -> [InlineSpan] {
        var result: [InlineSpan] = []
        for span in self where !span.text.isEmpty {
            if let last = result.last, last.sameStyle(as: span) {
                result[result.count - 1] = last.with(text: last.text + span.text)
            } else {
                result.append(span)
            }
        }
        return result
    }

    var containsCode: Bool { contains { $0.code == true } }
}

public extension Block {
    var plainText: String {
        switch self {
        case .paragraph(let spans):
            return spans.plainText
        case .list(let list):
            return list.items.map { $0.spans.plainText }.joined(separator: "\n")
        case .code(let text, _):
            return text
        case .table(let table):
            var rows: [String] = []
            if let header = table.header {
                rows.append(header.cells.map(\.plainText).joined(separator: "\t"))
            }
            rows.append(contentsOf: table.rows.map { $0.cells.map(\.plainText).joined(separator: "\t") })
            return rows.joined(separator: "\n")
        case .image(_, let alt, _, _):
            return alt ?? ""
        case .equation(let text, _, _):
            return text
        case .unsupported(let kind, let altText, _):
            return altText ?? kind
        }
    }
}

public extension SectionNode {
    func allBlocks() -> [Block] {
        blocks + children.flatMap { $0.allBlocks() }
    }
}

public extension Topic {
    var searchText: String {
        var parts: [String] = [title, metadata ?? ""]
        for section in sections {
            parts.append(contentsOf: section.searchParts())
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var shortTitle: String {
        let stripped = title.replacingOccurrences(of: #"^(Вопрос|Билет|Тема|Question)\s*№?\s*\d+[\.\:\-–—]?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        return stripped.isEmpty ? title : stripped
    }
}

public extension SectionNode {
    func searchParts() -> [String] {
        [title] + blocks.map(\.plainText) + children.flatMap { $0.searchParts() }
    }
}

public extension NormalizedDocument {
    var fullText: String {
        ([title, subtitle ?? ""] + frontMatter.map(\.plainText) + topics.flatMap { [$0.title, $0.metadata ?? ""] + $0.sections.flatMap { $0.searchParts() } })
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
