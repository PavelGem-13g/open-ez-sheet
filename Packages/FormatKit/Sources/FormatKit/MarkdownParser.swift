import Foundation
import EZSheetCore

final class MarkdownInlineParser {
    private struct Style {
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var code = false
        var link: String?
        var baseline: Int?
    }

    private let diagnostics: FormatDiagnosticBag
    private let footnotes: FormatFootnoteStore
    private let options: DocumentImportOptions
    private var chars: [Character] = []

    init(diagnostics: FormatDiagnosticBag, footnotes: FormatFootnoteStore, options: DocumentImportOptions) {
        self.diagnostics = diagnostics
        self.footnotes = footnotes
        self.options = options
    }

    func parse(_ text: String) -> [InlineSpan] {
        chars = Array(text)
        return parseRange(0, chars.count, style: Style()).filter { !$0.text.isEmpty }
    }

    private func span(_ text: String, style: Style) -> InlineSpan? {
        let decoded = FormatText.decodeEntities(text)
        guard !decoded.isEmpty else { return nil }
        return InlineSpan(
            text: decoded,
            bold: style.bold ? true : nil,
            italic: style.italic ? true : nil,
            underline: style.underline ? true : nil,
            strike: style.strike ? true : nil,
            code: style.code ? true : nil,
            link: style.link,
            baseline: style.baseline
        )
    }

    private func parseRange(_ start: Int, _ end: Int, style: Style) -> [InlineSpan] {
        var spans: [InlineSpan] = []
        var buffer = ""
        var i = start
        let n = end
        func flush() {
            if !buffer.isEmpty {
                if let s = span(buffer, style: style) { spans.append(s) }
                buffer = ""
            }
        }
        func appendRaw(_ literal: String) {
            if let s = span(literal, style: style) { spans.append(s) }
        }
        func matches(_ literal: String, at index: Int) -> Bool {
            let arr = Array(literal)
            guard index + arr.count <= n else { return false }
            for k in 0..<arr.count where chars[index + k] != arr[k] { return false }
            return true
        }
        func findSequence(_ literal: String, from index: Int) -> Int? {
            let arr = Array(literal)
            guard !arr.isEmpty else { return nil }
            var j = index
            while j <= n - arr.count {
                if chars[j] == "\\" { j += 2; continue }
                var ok = true
                for k in 0..<arr.count where chars[j + k] != arr[k] { ok = false; break }
                if ok { return j }
                j += 1
            }
            return nil
        }
        func findClosingTag(_ tag: String, from index: Int) -> (start: Int, end: Int)? {
            let target = "</\(tag)"
            let arr = Array(target.lowercased())
            var j = index
            while j <= n - arr.count {
                var ok = true
                for k in 0..<arr.count {
                    let ch = chars[j + k]
                    let norm: Character = ch.isLetter ? Character(ch.lowercased()) : ch
                    if norm != arr[k] { ok = false; break }
                }
                if ok {
                    var k = j + arr.count
                    while k < n && chars[k].isWhitespace { k += 1 }
                    if k < n && chars[k] == ">" { return (j, k + 1) }
                }
                j += 1
            }
            return nil
        }
        func findMatching(_ open: Character, _ close: Character, from index: Int) -> Int? {
            var depth = 1
            var j = index
            while j < n {
                if chars[j] == "\\" { j += 2; continue }
                if chars[j] == "`" {
                    var run = 0
                    var k = j
                    while k < n && chars[k] == "`" { run += 1; k += 1 }
                    if let closing = findBacktickRun(run, from: k) { j = closing + run; continue }
                }
                if chars[j] == open { depth += 1 }
                else if chars[j] == close {
                    depth -= 1
                    if depth == 0 { return j }
                }
                j += 1
            }
            return nil
        }
        func findBacktickRun(_ run: Int, from index: Int) -> Int? {
            var j = index
            while j < n {
                if chars[j] == "`" {
                    var count = 0
                    var k = j
                    while k < n && chars[k] == "`" { count += 1; k += 1 }
                    if count == run { return j }
                    j = k
                } else {
                    j += 1
                }
            }
            return nil
        }

        while i < n {
            let ch = chars[i]
            if ch == "\\" {
                if i + 1 < n, "\\`*_{}[]()#+-.!~>|$".contains(chars[i + 1]) {
                    buffer.append(chars[i + 1])
                    i += 2
                } else {
                    buffer.append(ch)
                    i += 1
                }
                continue
            }
            if ch == "`" {
                var run = 0
                var k = i
                while k < n && chars[k] == "`" { run += 1; k += 1 }
                if let closing = findBacktickRun(run, from: k) {
                    flush()
                    var inner = String(chars[k..<closing])
                    if inner.hasPrefix(" ") && inner.hasSuffix(" ") && inner.count > 2 {
                        inner = String(inner.dropFirst().dropLast())
                    }
                    var codeStyle = style
                    codeStyle.code = true
                    if let s = span(inner, style: codeStyle) { spans.append(s) }
                    i = closing + run
                } else {
                    buffer += String(repeating: "`", count: run)
                    i = k
                }
                continue
            }
            if ch == "!" && i + 1 < n && chars[i + 1] == "[" {
                if let closeBracket = findMatching("[", "]", from: i + 2),
                   closeBracket + 1 < n, chars[closeBracket + 1] == "(",
                   let closeParen = findMatching("(", ")", from: closeBracket + 2) {
                    let alt = String(chars[(i + 2)..<closeBracket]).trimmed
                    let url = String(chars[(closeBracket + 2)..<closeParen]).trimmed
                    let lower = url.lowercased()
                    if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:") {
                        diagnostics.add("md_remote_image", severity: .warning, message: "Внешнее изображение «\(alt)» не загружается.", location: "markdown")
                    } else {
                        diagnostics.add("md_asset_missing", severity: .warning, message: "Локальное изображение «\(alt.isEmpty ? url : alt)» не загружается при импорте Markdown.", location: "markdown")
                    }
                    flush()
                    let placeholder = alt.isEmpty ? "[изображение]" : "[изображение: \(alt)]"
                    if let s = span(placeholder, style: style) { spans.append(s) }
                    i = closeParen + 1
                    continue
                }
            }
            if ch == "[" {
                if i + 1 < n && chars[i + 1] == "^" {
                    if let closing = findSequence("]", from: i + 2) {
                        let id = String(chars[(i + 2)..<closing]).trimmed
                        if footnotes.has(id) {
                            flush()
                            spans.append(footnotes.reference(id))
                            i = closing + 1
                            continue
                        }
                    }
                }
                if let closeBracket = findMatching("[", "]", from: i + 1),
                   closeBracket + 1 < n, chars[closeBracket + 1] == "(",
                   let closeParen = findMatching("(", ")", from: closeBracket + 2) {
                    let labelRange = (i + 1)..<closeBracket
                    let rawURL = String(chars[(closeBracket + 2)..<closeParen]).trimmed
                    let url: String
                    if rawURL.hasPrefix("<"), let closeAngle = rawURL.firstIndex(of: ">") {
                        url = String(rawURL[rawURL.index(after: rawURL.startIndex)..<closeAngle]).trimmed
                    } else if let space = rawURL.firstIndex(where: { $0.isWhitespace }) {
                        url = String(rawURL[..<space]).trimmed
                    } else {
                        url = rawURL
                    }
                    if let normalized = FormatText.normalizeURL(url) {
                        flush()
                        var linkStyle = style
                        linkStyle.link = normalized
                        spans.append(contentsOf: parseRange(labelRange.lowerBound, labelRange.upperBound, style: linkStyle))
                    } else {
                        diagnostics.add("md_link_unsupported", severity: .warning, message: "Ссылка с неподдерживаемой схемой оставлена текстом: \(rawURL.prefix(80)).", location: "markdown")
                        buffer.append(contentsOf: chars[i..<(closeParen + 1)])
                    }
                    i = closeParen + 1
                    continue
                }
                buffer.append("[")
                i += 1
                continue
            }
            if ch == "<" {
                if matches("<!--", at: i), let end = findSequence("-->", from: i + 4) {
                    i = end + 3
                    continue
                }
                if let closing = findSequence(">", from: i + 1) {
                    let inner = String(chars[(i + 1)..<closing]).trimmed
                    let lowerInner = inner.lowercased()
                    if lowerInner.hasPrefix("http://") || lowerInner.hasPrefix("https://") || lowerInner.hasPrefix("mailto:") {
                        if let normalized = FormatText.normalizeURL(inner) {
                            flush()
                            var linkStyle = style
                            linkStyle.link = normalized
                            if let s = span(inner, style: linkStyle) { spans.append(s) }
                            i = closing + 1
                            continue
                        }
                    }
                    let isTag = inner.range(of: #"^/?[A-Za-z][A-Za-z0-9]*(\s[^>]*)?/?$"#, options: .regularExpression) != nil
                    if isTag {
                        let tag = extractTagName(inner)
                        if lowerInner.hasPrefix("/") {
                            i = closing + 1
                            continue
                        }
                        if tag == "br" {
                            flush()
                            buffer.append("\n")
                            i = closing + 1
                            continue
                        }
                        if ["script", "style", "iframe", "object"].contains(tag) {
                            diagnostics.add("md_html_sanitized", severity: .warning, message: "HTML-тег <\(tag)> и его содержимое удалены.", location: "markdown")
                            if let close = findClosingTag(tag, from: closing + 1) {
                                i = close.end
                            } else {
                                i = n
                            }
                            continue
                        }
                        if ["u", "sub", "sup"].contains(tag) {
                            if let close = findClosingTag(tag, from: closing + 1) {
                                flush()
                                var next = style
                                if tag == "u" { next.underline = true }
                                if tag == "sub" { next.baseline = -1 }
                                if tag == "sup" { next.baseline = 1 }
                                spans.append(contentsOf: parseRange(closing + 1, close.start, style: next))
                                i = close.end
                                continue
                            }
                        }
                        diagnostics.add("md_html_sanitized", severity: .warning, message: "HTML-тег <\(tag)> удалён при импорте Markdown.", location: "markdown")
                        i = closing + 1
                        continue
                    }
                }
                buffer.append("<")
                i += 1
                continue
            }
            if ch == "*" || ch == "_" || ch == "~" {
                let runStart = i
                var run = 0
                while i + run < n && chars[i + run] == ch { run += 1 }
                let prev: Character? = runStart > start ? chars[runStart - 1] : nil
                let next: Character? = runStart + run < n ? chars[runStart + run] : nil
                let prevIsWord = prev?.isLetter == true || prev?.isNumber == true
                let canOpenSingle = !(ch == "_" && prevIsWord) && next?.isWhitespace != true
                var handled = false
                if ch == "~" {
                    if run >= 2 {
                        if let closing = findSequence("~~", from: i + 2) {
                            flush()
                            var nextStyle = style
                            nextStyle.strike = true
                            spans.append(contentsOf: parseRange(i + 2, closing, style: nextStyle))
                            i = closing + 2
                            handled = true
                        }
                    }
                } else if run >= 3 {
                    let delim = String(repeating: ch, count: 3)
                    if let closing = findSequence(delim, from: i + 3) {
                        flush()
                        var nextStyle = style
                        nextStyle.bold = true
                        nextStyle.italic = true
                        spans.append(contentsOf: parseRange(i + 3, closing, style: nextStyle))
                        i = closing + 3
                        handled = true
                    }
                }
                if !handled && (ch != "~") && run >= 2 && canOpenSingle {
                    let delim = String(repeating: ch, count: 2)
                    if let closing = findSequence(delim, from: i + 2), closing > i + 2 || i + 2 < closing {
                        if !(ch == "_" && closing + 2 < n && chars[closing + 2].isLetter) {
                            flush()
                            var nextStyle = style
                            nextStyle.bold = true
                            spans.append(contentsOf: parseRange(i + 2, closing, style: nextStyle))
                            i = closing + 2
                            handled = true
                        }
                    }
                }
                if !handled && ch != "~" && canOpenSingle {
                    let delim = String(ch)
                    if let closing = findSequence(delim, from: i + 1), closing > i + 1 {
                        let after = closing + 1 < n ? chars[closing + 1] : nil
                        let validAfter = !(ch == "_" && after?.isLetter == true)
                        if validAfter {
                            flush()
                            var nextStyle = style
                            nextStyle.italic = true
                            spans.append(contentsOf: parseRange(i + 1, closing, style: nextStyle))
                            i = closing + 1
                            handled = true
                        }
                    }
                }
                if !handled {
                    buffer.append(contentsOf: chars[i..<(i + run)])
                    i += run
                }
                continue
            }
            buffer.append(ch)
            i += 1
        }
        flush()
        return spans
    }

    private func extractTagName(_ inner: String) -> String {
        var value = inner
        if value.hasPrefix("/") { value.removeFirst() }
        var name = ""
        for ch in value {
            if ch.isLetter || ch.isNumber || ch == "-" || ch == ":" {
                name.append(ch)
            } else {
                break
            }
        }
        return name.lowercased()
    }
}

struct MarkdownParser {
    private static let listRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*]|\d{1,9}[.)])\s+(.*)$"#)
    private static let atxRegex = try! NSRegularExpression(pattern: #"^[ \t]{0,3}(#{1,6})(?:[ \t]+(.*?))?[ \t]*#*[ \t]*$"#)
    private static let setextRegex = try! NSRegularExpression(pattern: #"^[ \t]{0,3}(=+|-+)[ \t]*$"#)
    private static let thematicRegex = try! NSRegularExpression(pattern: #"^[ \t]{0,3}((\*[ \t]*){3,}|(-[ \t]*){3,}|(_[ \t]*){3,})$"#)
    private static let tableDelimiterRegex = try! NSRegularExpression(pattern: #"^[ \t]*\|?[ \t]*:?-{1,}:?[ \t]*(\|[ \t]*:?-{1,}:?[ \t]*)+\|?[ \t]*$"#)
    private static let footnoteDefinitionRegex = try! NSRegularExpression(pattern: #"^\[\^([^\]]+)\]:[ \t]*(.*)$"#)
    private static let htmlTagRegex = try! NSRegularExpression(pattern: #"^[ \t]*<([A-Za-z][A-Za-z0-9]*)\b"#)

    func parse(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url)
        if data.count > options.maxTextBytes {
            throw ParserError.limitExceeded("размер Markdown-файла")
        }
        let decoded = try FormatText.decode(data: data, forced: options.encoding)
        let diagnostics = FormatDiagnosticBag()
        if decoded.wasAmbiguous {
            diagnostics.add("encoding_ambiguous", severity: .warning, message: "Кодировка определена как \(decoded.encodingName).", location: "file")
        }
        let normalized = FormatText.normalizeText(decoded.text)
        var lines = normalized.components(separatedBy: "\n")
        let front = extractFrontMatter(&lines)
        var footnoteTexts: [String: String] = [:]
        var filteredLines: [String] = []
        for line in lines {
            let ns = line as NSString
            if let m = Self.footnoteDefinitionRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) {
                let id = ns.substring(with: m.range(at: 1)).trimmed
                let text = ns.substring(with: m.range(at: 2)).trimmed
                if !id.isEmpty { footnoteTexts[id] = text }
                filteredLines.append("")
            } else {
                filteredLines.append(line)
            }
        }
        lines = filteredLines
        let footnotes = FormatFootnoteStore(texts: footnoteTexts)
        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        let inline = MarkdownInlineParser(diagnostics: diagnostics, footnotes: footnotes, options: options)
        var items = try parseBlocks(lines: lines, options: options, diagnostics: diagnostics, footnotes: footnotes, assets: assets, inline: inline, depth: 0)
        items = postProcessParagraphs(items)
        if items.isEmpty { throw ParserError.emptyFile }
        try checkCharacterAndBlockLimits(text: normalized, items: items, options: options)
        let result = finalizeImport(
            format: .markdown,
            parserVersion: FormatRegistry.descriptor(for: .markdown).parserVersion,
            items: items,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            explicitTitle: front.title,
            explicitSubtitle: front.subtitle,
            footnotes: footnotes.resolvedFootnotes(),
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: data.sha256Hex,
            h1AsTopics: options.h1AsTopics
        )
        return result
    }

    private func extractFrontMatter(_ lines: inout [String]) -> (title: String?, subtitle: String?) {
        guard let first = lines.first?.trimmed, first == "---" || first == "+++" else { return (nil, nil) }
        let delimiter = first
        var endIndex: Int?
        for i in 1..<min(lines.count, 200) {
            if lines[i].trimmed == delimiter { endIndex = i; break }
        }
        guard let endIndex else { return (nil, nil) }
        var title: String?
        var author: String?
        var date: String?
        for i in 1..<endIndex {
            let line = lines[i].trimmed
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let separator: String.Index?
            if delimiter == "---" { separator = line.firstIndex(of: ":") } else { separator = line.firstIndex(of: "=") }
            guard let sep = separator else { continue }
            let key = String(line[..<sep]).trimmed.lowercased()
            var value = String(line[line.index(after: sep)...]).trimmed
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            switch key {
            case "title": title = value
            case "author": author = value
            case "date": date = value
            default: break
            }
        }
        lines.removeSubrange(0...endIndex)
        let subtitleParts = [author, date].compactMap { $0 }.filter { !$0.isEmpty }
        return (title, subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " · "))
    }

    private func parseBlocks(
        lines: [String],
        options: DocumentImportOptions,
        diagnostics: FormatDiagnosticBag,
        footnotes: FormatFootnoteStore,
        assets: FormatAssetStore,
        inline: MarkdownInlineParser,
        depth: Int
    ) throws -> [ContentItem] {
        if depth > options.maxNestingDepth {
            throw ParserError.limitExceeded("глубина вложенности Markdown")
        }
        var items: [ContentItem] = []
        var i = 0
        let count = lines.count
        while i < count {
            if Task.isCancelled { throw ParserError.cancelled }
            let line = lines[i]
            let trimmed = line.trimmed
            if trimmed.isEmpty { i += 1; continue }

            // Fenced code block
            if let fence = fenceStart(line) {
                let info = fence.info
                let language = info.split(separator: " ").first.map { String($0).trimmed }.flatMap { $0.isEmpty ? nil : $0 }
                var codeLines: [String] = []
                i += 1
                var closed = false
                while i < count {
                    if isFenceClose(lines[i], char: fence.char, length: fence.length) {
                        closed = true
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                if !closed {
                    diagnostics.add("md_unclosed_code_fence", severity: .warning, message: "Незакрытый блок кода; содержимое сохранено до конца файла.", location: "markdown")
                }
                let code = codeLines.joined(separator: "\n")
                if !code.isEmpty || language != nil {
                    items.append(.block(.code(text: code, language: language)))
                }
                continue
            }

            // Display math
            if trimmed.hasPrefix("$$") || trimmed == "\\[" {
                let closer = trimmed.hasPrefix("$$") ? "$$" : "\\]"
                let opener = trimmed.hasPrefix("$$") ? "$$" : "\\["
                var mathLines: [String] = []
                var closed = false
                if trimmed.hasPrefix(opener) && trimmed.hasSuffix(closer) && trimmed.count > opener.count + closer.count {
                    let inner = String(trimmed.dropFirst(opener.count).dropLast(closer.count)).trimmed
                    items.append(.block(.equation(text: inner, latex: inner)))
                    i += 1
                    continue
                }
                if trimmed == opener || trimmed == "$$" || trimmed == "\\[" {
                    i += 1
                    while i < count {
                        if lines[i].trimmed == closer {
                            closed = true
                            i += 1
                            break
                        }
                        mathLines.append(lines[i])
                        i += 1
                    }
                    if !closed {
                        diagnostics.add("md_unclosed_math", severity: .warning, message: "Незакрытая формула; содержимое сохранено.", location: "markdown")
                    }
                    let latex = mathLines.joined(separator: "\n").trimmed
                    if !latex.isEmpty { items.append(.block(.equation(text: latex, latex: latex))) }
                    continue
                }
            }

            // ATX heading
            let nsLine = line as NSString
            if let m = Self.atxRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)) {
                let hashes = nsLine.substring(with: m.range(at: 1)).count
                let rawText = m.range(at: 2).location == NSNotFound ? "" : nsLine.substring(with: m.range(at: 2))
                let text = inline.parse(rawText).plainText.trimmed
                if !text.isEmpty { items.append(.heading(level: hashes, text: text)) }
                i += 1
                continue
            }

            // Setext heading
            if i + 1 < count, let level = setextLevel(lines[i + 1], textLine: line) {
                let text = inline.parse(trimmed).plainText.trimmed
                if !text.isEmpty { items.append(.heading(level: level, text: text)) }
                i += 2
                continue
            }

            // Thematic break
            if Self.thematicRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)) != nil {
                i += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                diagnostics.add("md_blockquote_flattened", severity: .warning, message: "Содержимое цитаты сохранено абзацами.", location: "markdown")
                var quoteLines: [String] = []
                while i < count {
                    let q = lines[i].trimmed
                    guard q.hasPrefix(">") else { break }
                    var content = String(q.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    i += 1
                }
                let inner = try parseBlocks(lines: quoteLines, options: options, diagnostics: diagnostics, footnotes: footnotes, assets: assets, inline: inline, depth: depth + 1)
                items.append(contentsOf: inner)
                continue
            }

            // HTML table blocks
            if trimmed.lowercased().hasPrefix("<table") {
                var html = line
                if !trimmed.lowercased().contains("</table>") {
                    i += 1
                    while i < count {
                        html += "\n" + lines[i]
                        if lines[i].lowercased().contains("</table>") { i += 1; break }
                        i += 1
                    }
                } else {
                    i += 1
                }
                if let table = try HTMLRenderer.parseTable(html: html, options: options, diagnostics: diagnostics, footnotes: footnotes, assets: assets) {
                    items.append(.block(.table(table)))
                } else {
                    diagnostics.add("md_html_sanitized", severity: .warning, message: "Некорректная HTML-таблица пропущена.", location: "markdown")
                }
                continue
            }

            // GFM pipe table
            if line.contains("|"), i + 1 < count, isTableDelimiter(lines[i + 1]) {
                let headerCells = splitTableRow(line)
                let columnCount = max(1, headerCells.count)
                i += 2
                var bodyRows: [TableRow] = []
                while i < count {
                    let rowLine = lines[i]
                    if rowLine.trimmed.isEmpty || !rowLine.contains("|") { break }
                    let cells = splitTableRow(rowLine)
                    var tableCells = cells.map { TableCell(spans: normalizeInline(inline.parse($0.trimmed))) }
                    if tableCells.count < columnCount {
                        tableCells.append(contentsOf: Array(repeating: TableCell(spans: []), count: columnCount - tableCells.count))
                    } else if tableCells.count > columnCount {
                        tableCells = Array(tableCells.prefix(columnCount))
                    }
                    bodyRows.append(TableRow(cells: tableCells))
                    i += 1
                }
                var headerCellsConverted = headerCells.map { TableCell(spans: normalizeInline(inline.parse($0.trimmed))) }
                if headerCellsConverted.count < columnCount {
                    headerCellsConverted.append(contentsOf: Array(repeating: TableCell(spans: []), count: columnCount - headerCellsConverted.count))
                }
                let header = TableRow(cells: headerCellsConverted)
                items.append(.block(.table(TableBlock(header: header, rows: bodyRows, columnCount: columnCount))))
                continue
            }

            // Lists
            if let firstItem = listMatch(line) {
                var itemLines: [(indent: Int, marker: String, ordered: Bool, text: String)] = [firstItem]
                i += 1
                while i < count {
                    let next = lines[i]
                    if next.trimmed.isEmpty { break }
                    if let match = listMatch(next) {
                        itemLines.append(match)
                        i += 1
                        continue
                    }
                    let indent = leadingIndent(next)
                    if indent >= firstItem.indent + 2, let last = itemLines.indices.last {
                        itemLines[last].text += " " + next.trimmed
                        i += 1
                        continue
                    }
                    break
                }
                for item in itemLines {
                    let level = min(6, max(0, item.indent / 2))
                    let spans = normalizeInline(inline.parse(item.text.trimmed))
                    let marker: String? = item.ordered ? nil : (level == 0 ? "•" : (level == 1 ? "◦" : "▪"))
                    if !spans.plainText.trimmed.isEmpty {
                        items.append(.listItem(ListItem(level: level, marker: marker, spans: spans), ordered: item.ordered))
                    }
                }
                continue
            }

            // Indented code block
            if line.hasPrefix("    ") || line.hasPrefix("\t") {
                var codeLines: [String] = []
                while i < count {
                    let l = lines[i]
                    if l.hasPrefix("    ") {
                        codeLines.append(String(l.dropFirst(4)))
                        i += 1
                    } else if l.hasPrefix("\t") {
                        codeLines.append(String(l.dropFirst()))
                        i += 1
                    } else if l.trimmed.isEmpty {
                        codeLines.append("")
                        i += 1
                    } else {
                        break
                    }
                }
                while codeLines.last?.isEmpty == true { codeLines.removeLast() }
                let code = codeLines.joined(separator: "\n")
                if !code.trimmed.isEmpty { items.append(.block(.code(text: code, language: nil))) }
                continue
            }

            // Paragraph
            var paragraphLines: [String] = []
            while i < count {
                let l = lines[i]
                if l.trimmed.isEmpty { break }
                if !paragraphLines.isEmpty {
                    if isBlockStart(lines, at: i) { break }
                    if i + 1 < count, setextLevel(lines[i + 1], textLine: l) != nil { break }
                }
                paragraphLines.append(l)
                i += 1
            }
            if !paragraphLines.isEmpty {
                var paragraph = ""
                for (idx, l) in paragraphLines.enumerated() {
                    let hardBreak = l.hasSuffix("  ") || l.hasSuffix("\\")
                    var clean = l.trimmed
                    if hardBreak && clean.hasSuffix("\\") { clean.removeLast() }
                    if idx == 0 {
                        paragraph = clean
                    } else {
                        let previousHard = paragraphLines[idx - 1].hasSuffix("  ") || paragraphLines[idx - 1].hasSuffix("\\")
                        paragraph += (previousHard ? "\n" : " ") + clean
                    }
                    _ = hardBreak
                }
                let spans = normalizeInline(inline.parse(paragraph.trimmed))
                if !spans.plainText.trimmed.isEmpty {
                    items.append(.block(.paragraph(spans)))
                }
            }
        }
        return items
    }

    private func postProcessParagraphs(_ items: [ContentItem]) -> [ContentItem] {
        // Keep raw paragraphs; list conversion already happened on explicit Markdown markers.
        items
    }

    private func fenceStart(_ line: String) -> (char: Character, length: Int, info: String)? {
        var spaces = 0
        var index = line.startIndex
        while index < line.endIndex && line[index] == " " && spaces < 4 {
            spaces += 1
            index = line.index(after: index)
        }
        guard spaces <= 3, index < line.endIndex else { return nil }
        let ch = line[index]
        guard ch == "`" || ch == "~" else { return nil }
        var count = 0
        var cursor = index
        while cursor < line.endIndex && line[cursor] == ch {
            count += 1
            cursor = line.index(after: cursor)
        }
        guard count >= 3 else { return nil }
        let info = String(line[cursor...]).trimmed
        if ch == "`" && info.contains("`") { return nil }
        return (ch, count, info)
    }

    private func isFenceClose(_ line: String, char: Character, length: Int) -> Bool {
        let trimmed = line.trimmed
        guard !trimmed.isEmpty else { return false }
        var count = 0
        for ch in trimmed {
            if ch == char { count += 1 } else if ch.isWhitespace && count >= length { return true } else { break }
        }
        return count >= length && trimmed.allSatisfy { $0 == char || $0.isWhitespace }
    }

    private func setextLevel(_ line: String, textLine: String) -> Int? {
        let trimmedText = textLine.trimmed
        guard !trimmedText.isEmpty else { return nil }
        if trimmedText.hasPrefix("#") || trimmedText.hasPrefix(">") || listMatch(textLine) != nil { return nil }
        let ns = line as NSString
        guard let m = Self.setextRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        let marker = ns.substring(with: m.range(at: 1))
        return marker.hasPrefix("=") ? 1 : 2
    }

    private func isTableDelimiter(_ line: String) -> Bool {
        let ns = line as NSString
        return Self.tableDelimiterRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) != nil
    }

    private func splitTableRow(_ line: String) -> [String] {
        let chars = Array(line.trimmed)
        var cells: [String] = []
        var current = ""
        var i = 0
        let start = chars.first == "|" ? 1 : 0
        let end = chars.last == "|" && chars.count > start ? chars.count - 1 : chars.count
        var inCode = false
        while i < end {
            let ch = chars[i]
            if ch == "\\" && i + 1 < end && chars[i + 1] == "|" {
                current.append("\\|")
                i += 2
                continue
            }
            if ch == "`" { inCode.toggle() }
            if ch == "|" && !inCode {
                cells.append(current.trimmed)
                current = ""
                i += 1
                continue
            }
            current.append(ch)
            i += 1
        }
        cells.append(current.trimmed)
        return cells
    }

    private func listMatch(_ line: String) -> (indent: Int, marker: String, ordered: Bool, text: String)? {
        let ns = line as NSString
        guard let m = Self.listRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        let marker = ns.substring(with: m.range(at: 2))
        let text = ns.substring(with: m.range(at: 3))
        let ordered = marker.first?.isNumber == true
        return (leadingIndent(line), marker, ordered, text)
    }

    private func leadingIndent(_ line: String) -> Int {
        var result = 0
        for ch in line {
            if ch == " " { result += 1 }
            else if ch == "\t" { result += 4 }
            else { break }
        }
        return result
    }

    private func isBlockStart(_ lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        let trimmed = line.trimmed
        if trimmed.isEmpty { return true }
        if fenceStart(line) != nil { return true }
        if trimmed.hasPrefix("$$") || trimmed == "\\[" { return true }
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        if Self.atxRegex.firstMatch(in: line, options: [], range: range) != nil { return true }
        if Self.thematicRegex.firstMatch(in: line, options: [], range: range) != nil { return true }
        if trimmed.hasPrefix(">") { return true }
        if trimmed.lowercased().hasPrefix("<table") { return true }
        if line.hasPrefix("    ") || line.hasPrefix("\t") { return true }
        if listMatch(line) != nil { return true }
        if line.contains("|"), index + 1 < lines.count, isTableDelimiter(lines[index + 1]) { return true }
        return false
    }
}
