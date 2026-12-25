import Foundation
import EZSheetCore

struct TextFormatParser {
    private static let examHeadingRegex = try! NSRegularExpression(
        pattern: #"^(Вопрос|Билет|Тема|Question|Глава|Раздел)\s*№?\s*\d+"#,
        options: [.caseInsensitive]
    )
    private static let unorderedRegex = try! NSRegularExpression(
        pattern: #"^([ \u00A0]*)([•◦▪▫‣–—*\-])\s+(.+)$"#
    )
    private static let orderedRegex = try! NSRegularExpression(
        pattern: #"^([ \u00A0]*)(\d+[\.\)]|[а-яa-z][\.\)])\s+(.+)$"#,
        options: [.caseInsensitive]
    )

    func parseTXT(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url)
        if data.count > options.maxTextBytes {
            throw ParserError.limitExceeded("размер текстового файла")
        }
        let decoded = try FormatText.decode(data: data, forced: options.encoding)
        let diagnostics = FormatDiagnosticBag()
        if decoded.wasAmbiguous {
            diagnostics.add(
                "encoding_ambiguous",
                severity: .warning,
                message: "Кодировка определена как \(decoded.encodingName). Проверьте текст и при необходимости выберите кодировку вручную.",
                location: "file"
            )
        }
        let items = try parsePlainText(decoded.text, options: options, diagnostics: diagnostics, interpretMarkdown: false)
        if items.isEmpty { throw ParserError.emptyFile }
        try checkCharacterAndBlockLimits(text: decoded.text, items: items, options: options)
        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        let fallback = url.deletingPathExtension().lastPathComponent
        let result = finalizeImport(
            format: .txt,
            parserVersion: FormatRegistry.descriptor(for: .txt).parserVersion,
            items: items,
            fallbackTitle: fallback,
            footnotes: [],
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: data.sha256Hex,
            h1AsTopics: options.h1AsTopics
        )
        return result
    }

    func parsePlainText(_ rawText: String, options: DocumentImportOptions, diagnostics: FormatDiagnosticBag, interpretMarkdown: Bool) throws -> [ContentItem] {
        let text = FormatText.normalizeText(rawText)
        let lines = text.components(separatedBy: "\n")
        var items: [ContentItem] = []
        var paragraph = ""
        var headingFound = false

        func flushParagraph() {
            let clean = paragraph.trimmed
            paragraph = ""
            guard !clean.isEmpty else { return }
            items.append(.block(.paragraph([InlineSpan.plain(clean)])))
        }

        func listMatch(_ line: String) -> (level: Int, marker: String, ordered: Bool, text: String)? {
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let m = Self.unorderedRegex.firstMatch(in: line, options: [], range: range) {
                let indent = ns.substring(with: m.range(at: 1))
                let marker = ns.substring(with: m.range(at: 2))
                let body = ns.substring(with: m.range(at: 3))
                return (indentLevel(indent), marker, false, body)
            }
            if let m = Self.orderedRegex.firstMatch(in: line, options: [], range: range) {
                let indent = ns.substring(with: m.range(at: 1))
                let marker = ns.substring(with: m.range(at: 2))
                let body = ns.substring(with: m.range(at: 3))
                return (indentLevel(indent), marker, true, body)
            }
            return nil
        }

        for line in lines {
            let trimmed = line.trimmed
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            let ns = trimmed as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            if Self.examHeadingRegex.firstMatch(in: trimmed, options: [], range: fullRange) != nil {
                flushParagraph()
                items.append(.heading(level: 1, text: trimmed))
                headingFound = true
                continue
            }
            if let match = listMatch(line) {
                flushParagraph()
                let item = ListItem(level: match.level, marker: match.ordered ? match.marker : match.marker, spans: [InlineSpan.plain(match.text.trimmed)])
                items.append(.listItem(item, ordered: match.ordered))
                continue
            }
            if paragraph.isEmpty {
                paragraph = trimmed
            } else {
                let prev = paragraph
                let lastChar = prev.last ?? " "
                let endsSentence = ".!?…:;".contains(lastChar)
                let nextStartsLower = trimmed.first.map { $0.isLowercase } ?? false
                if !endsSentence && nextStartsLower {
                    paragraph += " " + trimmed
                } else {
                    flushParagraph()
                    paragraph = trimmed
                }
            }
        }
        flushParagraph()
        if headingFound {
            diagnostics.add(
                "structure_heuristic",
                severity: .warning,
                message: "Заголовки определены по шаблонам экзаменационных вопросов.",
                location: "structure"
            )
        }
        return items
    }

    private func indentLevel(_ indent: String) -> Int {
        let spaces = indent.reduce(0) { $0 + ($1 == "\u{00A0}" ? 1 : 1) }
        return min(6, max(0, spaces / 2))
    }
}
