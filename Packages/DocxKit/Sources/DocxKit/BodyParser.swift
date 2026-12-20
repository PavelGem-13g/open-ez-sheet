import Foundation
import EZSheetCore

struct BodyItem {
    enum Kind {
        case heading(level: Int, text: String)
        case block(Block)
        case listItem(ListItem, ordered: Bool)
    }
    var kind: Kind
    var maxFontSize: Double
}

private struct ExtractionContext {
    var hasLineBreak = false
    var maxFontSize: Double = 0
    var monoRuns = 0
}

private enum InlineToken {
    case span(InlineSpan)
    case image(ResolvedImage)
    case unsupported(kind: String, alt: String?, diagnosticId: String)
}

final class FootnoteContext {
    private var texts: [String: String]
    private var numbers: [String: Int] = [:]
    private var order: [String] = []

    init(footnotes: [String: String], endnotes: [String: String]) {
        var all: [String: String] = [:]
        for (id, text) in footnotes { all["fn-\(id)"] = text }
        for (id, text) in endnotes { all["en-\(id)"] = text }
        texts = all
    }

    func span(for id: String) -> InlineSpan {
        let number: Int
        if let existing = numbers[id] {
            number = existing
        } else {
            order.append(id)
            number = order.count
            numbers[id] = number
        }
        return InlineSpan(text: "[\(number)]", baseline: 1, footnoteId: id)
    }

    func resolvedFootnotes() -> [Footnote] {
        order.compactMap { id in
            guard let text = texts[id], !text.isEmpty else { return nil }
            return Footnote(id: id, text: text)
        }
    }
}

final class BodyParser {
    static let monospaceFontMarkers = [
        "dejavu sans mono", "sf mono", "menlo", "monaco", "consolas", "courier new",
        "courier", "liberation mono", "jetbrains mono", "fira code",
        "roboto mono", "noto sans mono", "source code pro"
    ]
    private static let manualMarkers: Set<Character> = ["•", "◦", "▪", "▫", "‣", "-", "–", "—"]

    private let styles: DocxStyles
    private let numbering: DocxNumbering
    private let relationships: [String: Relationship]
    private let media: DocxMedia
    private let footnotes: FootnoteContext
    private let diagnostics: DiagnosticBag
    private let options: ParseOptions
    private(set) var inlineCodeRunCount = 0
    private(set) var pageBreakCount = 0

    init(
        styles: DocxStyles,
        numbering: DocxNumbering,
        relationships: [String: Relationship],
        media: DocxMedia,
        footnotes: FootnoteContext,
        diagnostics: DiagnosticBag,
        options: ParseOptions
    ) {
        self.styles = styles
        self.numbering = numbering
        self.relationships = relationships
        self.media = media
        self.footnotes = footnotes
        self.diagnostics = diagnostics
        self.options = options
    }

    func parseBody(_ body: XMLNode) throws -> [BodyItem] {
        var items: [BodyItem] = []
        try walkContainer(body, into: &items)
        return items
    }

    private func walkContainer(_ node: XMLNode, into items: inout [BodyItem]) throws {
        for child in node.children {
            if Task.isCancelled { throw ParserError.cancelled }
            switch child.name {
            case "p":
                items.append(contentsOf: try parseParagraph(child, inTable: false))
            case "tbl":
                let (table, _) = try parseTable(child)
                items.append(BodyItem(kind: .block(.table(table)), maxFontSize: 0))
            case "sdt":
                if let content = child.child("sdtContent") {
                    try walkContainer(content, into: &items)
                }
            case "ins", "moveTo":
                try walkContainer(child, into: &items)
            case "del", "moveFrom", "sectPr", "bookmarkStart", "bookmarkEnd", "commentRangeStart", "commentRangeEnd":
                continue
            case "AlternateContent":
                if let chosen = chooseAlternate(child) {
                    try walkContainer(chosen, into: &items)
                }
            case "altChunk":
                diagnostics.add("unsupported_object", message: "Встроенный altChunk не поддерживается.", location: "body")
                items.append(BodyItem(kind: .block(.unsupported(kind: "altChunk", altText: nil, diagnosticId: "unsupported_object")), maxFontSize: 0))
            case "customXml", "smartTag":
                try walkContainer(child, into: &items)
            default:
                if !child.children.isEmpty {
                    try walkContainer(child, into: &items)
                }
            }
        }
    }

    private func chooseAlternate(_ node: XMLNode) -> XMLNode? {
        if let choice = node.child("Choice") { return choice }
        if let fallback = node.child("Fallback") { return fallback }
        return nil
    }

    // MARK: - Paragraphs

    private func parseParagraph(_ p: XMLNode, inTable: Bool) throws -> [BodyItem] {
        let directProps = p.child("pPr").map(DocxStyles.parseParagraphProperties) ?? ParagraphProperties()
        let resolved = styles.resolvedParagraph(styleId: directProps.styleId, direct: directProps)
        let paragraphStyleId = resolved.properties.styleId

        if let heading = resolved.headingLevel, !inTable {
            var ctx = ExtractionContext()
            let tokens = extractTokens(from: p, paragraphStyleId: paragraphStyleId, link: nil, context: &ctx)
            let text = tokens.compactMap { token -> String? in
                if case .span(let span) = token { return span.text }
                return nil
            }.joined().replacingOccurrences(of: "\n", with: " ").trimmed
            if !text.isEmpty {
                return [BodyItem(kind: .heading(level: heading, text: text), maxFontSize: ctx.maxFontSize)]
            }
            return []
        }

        // Block equations (OMML) with a readable linear fallback.
        let mathNodes = p.descendants("oMath")
        if !mathNodes.isEmpty && !inTable {
            let mathText = mathNodes.flatMap { $0.descendants("t") }.map(\.stringValue).map { $0.trimmed }.filter { !$0.isEmpty }.joined(separator: " ")
            if !mathText.isEmpty {
                diagnostics.add("formula_fallback", severity: .info, message: "Формула сохранена в линейном текстовом виде.", location: "body")
            }
            var ctx = ExtractionContext()
            let tokens = extractTokens(from: p, paragraphStyleId: paragraphStyleId, link: nil, context: &ctx)
            var result: [BodyItem] = []
            if !tokens.isEmpty {
                result.append(contentsOf: try buildItemsFromTokens(tokens, resolved: resolved, ctx: ctx, inTable: false))
            }
            if !mathText.isEmpty {
                result.append(BodyItem(kind: .block(.equation(text: mathText)), maxFontSize: ctx.maxFontSize))
            }
            return result
        }

        var ctx = ExtractionContext()
        let tokens = extractTokens(from: p, paragraphStyleId: paragraphStyleId, link: nil, context: &ctx)
        if tokens.isEmpty { return [] }
        return try buildItemsFromTokens(tokens, resolved: resolved, ctx: ctx, inTable: inTable)
    }

    private func buildItemsFromTokens(
        _ tokens: [InlineToken],
        resolved: ResolvedParagraphStyle,
        ctx: ExtractionContext,
        inTable: Bool
    ) throws -> [BodyItem] {
        let hasImage = tokens.contains {
            if case .image = $0 { return true }
            if case .unsupported = $0 { return true }
            return false
        }

        let spans = tokens.compactMap { token -> InlineSpan? in
            if case .span(let span) = token { return span }
            return nil
        }.merged()
        let plain = spans.plainText

        // Code block: all non-whitespace runs are monospace and there is a code signal.
        let nonWhitespaceSpans = spans.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let allCode = !nonWhitespaceSpans.isEmpty && nonWhitespaceSpans.allSatisfy { $0.code == true }
        if !inTable && !hasImage && allCode {
            let indent = resolved.properties.leftIndent ?? 0
            let score = codeLikeScore(plain)
            if ctx.hasLineBreak || indent > 0 || score >= 2 {
                let normalized = normalizeCode(plain)
                if !normalized.isEmpty {
                    return [BodyItem(kind: .block(.code(text: normalized, language: inferLanguage(normalized))), maxFontSize: ctx.maxFontSize)]
                }
            }
        }

        if inTable {
            inlineCodeRunCount += ctx.monoRuns
            if spans.isEmpty { return [] }
            return [BodyItem(kind: .block(.paragraph(spans)), maxFontSize: ctx.maxFontSize)]
        }

        // Native list item.
        if !hasImage, let numId = resolved.properties.numId, numId != 0 {
            let ilvl = resolved.properties.ilvl ?? 0
            let (marker, ordered) = numbering.marker(numId: numId, ilvl: ilvl)
            inlineCodeRunCount += ctx.monoRuns
            let item = ListItem(level: ilvl, marker: marker, spans: spans.filter { !$0.text.isEmpty })
            if !item.spans.isEmpty {
                return [BodyItem(kind: .listItem(item, ordered: ordered), maxFontSize: ctx.maxFontSize)]
            }
        }

        // Manual bullet list item.
        if !hasImage, let (item, ordered) = detectManualListItem(in: spans) {
            inlineCodeRunCount += ctx.monoRuns
            return [BodyItem(kind: .listItem(item, ordered: ordered), maxFontSize: ctx.maxFontSize)]
        }

        // Split around images/unsupported inline objects.
        var items: [BodyItem] = []
        var buffer: [InlineSpan] = []
        func flushParagraph() {
            let merged = buffer.merged().filter { !$0.text.isEmpty }
            buffer.removeAll()
            guard !merged.isEmpty else { return }
            if !merged.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(BodyItem(kind: .block(.paragraph(merged)), maxFontSize: ctx.maxFontSize))
            }
        }
        for token in tokens {
            switch token {
            case .span(let span):
                if !span.text.isEmpty { buffer.append(span) }
            case .image(let image):
                flushParagraph()
                items.append(BodyItem(kind: .block(.image(assetId: image.assetId, alt: image.alt, width: image.width, height: image.height)), maxFontSize: 0))
            case .unsupported(let kind, let alt, let diagnosticId):
                flushParagraph()
                items.append(BodyItem(kind: .block(.unsupported(kind: kind, altText: alt, diagnosticId: diagnosticId)), maxFontSize: 0))
            }
        }
        flushParagraph()
        if !items.isEmpty {
            inlineCodeRunCount += ctx.monoRuns
        }
        return items
    }

    private func detectManualListItem(in spans: [InlineSpan]) -> (ListItem, Bool)? {
        guard !spans.isEmpty else { return nil }
        let combined = spans.plainText
        let leadingTrimmed = combined.drop(while: { $0 == " " || $0 == "\t" })
        guard let markerChar = leadingTrimmed.first, Self.manualMarkers.contains(markerChar) else { return nil }
        var remainder = leadingTrimmed.dropFirst()
        let hadSpace = remainder.first?.isWhitespace == true
        if ["-", "–", "—"].contains(markerChar) && !hadSpace { return nil }
        if markerChar == "—" && !hadSpace { return nil }
        while let first = remainder.first, first == " " || first == "\t" { remainder.removeFirst() }
        guard !remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        // Remove the marker from spans, preserving formatting of the remaining spans.
        let prefixString = String(leadingTrimmed.prefix(leadingTrimmed.count - remainder.count))
        var removed = prefixString.count
        var newSpans: [InlineSpan] = []
        for span in spans {
            if removed > 0 {
                let text = span.text
                if removed >= text.count {
                    removed -= text.count
                    continue
                } else {
                    let idx = text.index(text.startIndex, offsetBy: removed)
                    removed = 0
                    let rest = String(text[idx...])
                    if !rest.isEmpty { newSpans.append(span.with(text: rest)) }
                }
            } else {
                newSpans.append(span)
            }
        }
        let level = (markerChar == "◦" || markerChar == "▪" || markerChar == "▫" || markerChar == "‣") ? 1 : 0
        return (ListItem(level: level, marker: String(markerChar), spans: newSpans.filter { !$0.text.isEmpty }), false)
    }

    private func normalizeCode(_ raw: String) -> String {
        let withSpaces = raw.replacingOccurrences(of: "\t", with: "    ")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = withSpaces.components(separatedBy: "\n").map { line -> String in
            var s = line
            while let last = s.last, last == " " || last == "\t" { s.removeLast() }
            return s
        }
        while let first = lines.first, first.isEmpty { lines.removeFirst() }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private func codeLikeScore(_ text: String) -> Int {
        var score = 0
        for token in ["{", "}", ";", "#include", "//", "->", "::", "return ", "std::", "import ", "def "] {
            if text.contains(token) { score += 1 }
        }
        return score
    }

    private func inferLanguage(_ text: String) -> String? {
        if text.contains("#include") || text.contains("std::") || text.contains("int main") || text.contains("nullptr") { return "cpp" }
        if text.contains("def ") || text.contains("import ") { return "python" }
        if text.uppercased().contains("SELECT ") && text.uppercased().contains(" FROM ") { return "sql" }
        return nil
    }

    // MARK: - Inline extraction

    private func extractTokens(
        from container: XMLNode,
        paragraphStyleId: String?,
        link: String?,
        context: inout ExtractionContext,
        forceBold: Bool = false
    ) -> [InlineToken] {
        var tokens: [InlineToken] = []
        for child in container.children {
            switch child.name {
            case "r":
                tokens.append(contentsOf: extractRun(child, paragraphStyleId: paragraphStyleId, link: link, context: &context, forceBold: forceBold))
            case "hyperlink":
                let relId = child.attr("id")
                var url: String? = link
                if let relId = relId, let rel = relationships[relId] {
                    if rel.isExternal && isAllowedLink(rel.target) {
                        url = rel.target
                    }
                }
                tokens.append(contentsOf: extractTokens(from: child, paragraphStyleId: paragraphStyleId, link: url, context: &context, forceBold: forceBold))
            case "ins", "moveTo", "smartTag", "customXml", "dir", "bdo":
                tokens.append(contentsOf: extractTokens(from: child, paragraphStyleId: paragraphStyleId, link: link, context: &context, forceBold: forceBold))
            case "sdt":
                if let content = child.child("sdtContent") {
                    tokens.append(contentsOf: extractTokens(from: content, paragraphStyleId: paragraphStyleId, link: link, context: &context, forceBold: forceBold))
                }
            case "fldSimple":
                var fieldLink = link
                if let instr = child.attr("instr"), let parsed = parseFieldHyperlink(instr), isAllowedLink(parsed) {
                    fieldLink = parsed
                }
                tokens.append(contentsOf: extractTokens(from: child, paragraphStyleId: paragraphStyleId, link: fieldLink, context: &context, forceBold: forceBold))
            case "AlternateContent":
                if let chosen = chooseAlternate(child) {
                    tokens.append(contentsOf: extractTokens(from: chosen, paragraphStyleId: paragraphStyleId, link: link, context: &context, forceBold: forceBold))
                }
            case "del", "moveFrom", "rPr", "pPr", "bookmarkStart", "bookmarkEnd", "commentRangeStart", "commentRangeEnd",
                 "proofErr", "instrText", "delText", "moveFromRangeStart", "moveFromRangeEnd", "moveToRangeStart", "moveToRangeEnd",
                 "oMath", "oMathPara", "bookmark", "lastRenderedPageBreak":
                continue
            default:
                if !child.children.isEmpty {
                    tokens.append(contentsOf: extractTokens(from: child, paragraphStyleId: paragraphStyleId, link: link, context: &context, forceBold: forceBold))
                }
            }
        }
        return tokens
    }

    private func extractRun(
        _ run: XMLNode,
        paragraphStyleId: String?,
        link: String?,
        context: inout ExtractionContext,
        forceBold: Bool
    ) -> [InlineToken] {
        let rPr = run.child("rPr")
        let charStyle = rPr?.child("rStyle")?.attr("val")
        let direct = rPr.map(DocxStyles.parseRunFormat) ?? RunFormat()
        var format = styles.resolvedRun(characterStyleId: charStyle, paragraphStyleId: paragraphStyleId, direct: direct)
        if forceBold { format.bold = true }
        if let size = format.fontSize { context.maxFontSize = max(context.maxFontSize, size) }
        let mono = format.isMonospace
        var tokens: [InlineToken] = []
        var producedText = false

        func makeSpan(_ text: String, overridesBaseline: Int? = nil, footnoteId: String? = nil) -> InlineSpan {
            var span = InlineSpan(
                text: text,
                bold: format.bold == true ? true : nil,
                italic: format.italic == true ? true : nil,
                underline: format.underline == true ? true : nil,
                strike: format.strike == true ? true : nil,
                code: mono ? true : nil,
                link: link,
                baseline: overridesBaseline ?? ((format.baseline ?? 0) != 0 ? format.baseline : nil),
                footnoteId: footnoteId
            )
            if span.bold == nil { span.bold = nil }
            return span
        }

        for child in run.children {
            switch child.name {
            case "t":
                let text = child.stringValue
                if !text.isEmpty {
                    tokens.append(.span(makeSpan(text)))
                    producedText = true
                }
            case "tab":
                tokens.append(.span(makeSpan("\t")))
                producedText = true
            case "br":
                if child.attr("type")?.lowercased() == "page" {
                    pageBreakCount += 1
                } else {
                    tokens.append(.span(makeSpan("\n")))
                    context.hasLineBreak = true
                    producedText = true
                }
            case "cr":
                tokens.append(.span(makeSpan("\n")))
                context.hasLineBreak = true
                producedText = true
            case "noBreakHyphen":
                tokens.append(.span(makeSpan("\u{2011}")))
                producedText = true
            case "softHyphen":
                tokens.append(.span(makeSpan("\u{00AD}")))
                producedText = true
            case "sym":
                if let raw = child.attr("char"), let code = Int(raw, radix: 16), let scalar = UnicodeScalar(code) {
                    tokens.append(.span(makeSpan(String(scalar))))
                    producedText = true
                }
            case "drawing":
                tokens.append(contentsOf: extractDrawing(child, context: &context))
            case "pict":
                if let imageData = child.firstDescendant("imagedata"), let relId = imageData.attr("id") ?? imageData.attr("embed") {
                    let resolved = media.resolve(relId: relId, alt: nil, location: "pict")
                    tokens.append(imageToken(resolved))
                } else if let txbx = child.firstDescendant("txbxContent") {
                    let txt = extractPlainText(txbx)
                    if !txt.isEmpty { tokens.append(.span(makeSpan(txt))); producedText = true }
                }
            case "object":
                diagnostics.add("unsupported_object", message: "OLE-объект заменён заглушкой.", location: "object")
                let progId = child.firstDescendant("OLEObject")?.attr("ProgID") ?? child.firstDescendant("OLEObject")?.attr("Type")
                tokens.append(.unsupported(kind: "ole", alt: progId, diagnosticId: "unsupported_object"))
            case "footnoteReference":
                if let id = child.attr("id"), !id.isEmpty {
                    tokens.append(.span(footnotes.span(for: "fn-\(id)")))
                    producedText = true
                }
            case "endnoteReference":
                if let id = child.attr("id"), !id.isEmpty {
                    tokens.append(.span(footnotes.span(for: "en-\(id)")))
                    producedText = true
                }
            case "instrText", "delText", "rPr", "lastRenderedPageBreak", "fldChar", "commentReference",
                 "footnoteRef", "endnoteRef", "separator", "continuationSeparator", "pgNum":
                continue
            case "AlternateContent":
                if let chosen = chooseAlternate(child) {
                    tokens.append(contentsOf: extractRun(chosen, paragraphStyleId: paragraphStyleId, link: link, context: &context, forceBold: forceBold))
                }
            case "ruby":
                if let base = child.child("rubyBase") {
                    tokens.append(contentsOf: extractTokens(from: base, paragraphStyleId: paragraphStyleId, link: link, context: &context, forceBold: forceBold))
                }
            default:
                if !child.children.isEmpty {
                    let nested = extractTokens(from: child, paragraphStyleId: paragraphStyleId, link: link, context: &context, forceBold: forceBold)
                    if !nested.isEmpty {
                        tokens.append(contentsOf: nested)
                        producedText = true
                    }
                }
            }
        }
        if mono && producedText { context.monoRuns += 1 }
        return tokens
    }

    private func extractDrawing(_ drawing: XMLNode, context: inout ExtractionContext) -> [InlineToken] {
        let docPr = drawing.firstDescendant("docPr")
        let alt = docPr?.attr("descr") ?? docPr?.attr("title")
        let extent = drawing.firstDescendant("extent")
        let cx = extent?.attr("cx").flatMap(Double.init) ?? 0
        let cy = extent?.attr("cy").flatMap(Double.init) ?? 0
        _ = cx; _ = cy
        if let blip = drawing.firstDescendant("blip"), let relId = blip.attr("embed") ?? blip.attr("link") {
            if blip.attr("link") != nil && blip.attr("embed") == nil {
                diagnostics.add("unsupported_object", message: "Внешнее изображение не загружается.", location: "drawing")
                return [.unsupported(kind: "image", alt: alt, diagnosticId: "unsupported_object")]
            }
            let resolved = media.resolve(relId: relId, alt: alt, location: "drawing")
            return [imageToken(resolved)]
        }
        if let txbx = drawing.firstDescendant("txbxContent") {
            let text = extractPlainText(txbx)
            if !text.isEmpty {
                diagnostics.add("unsupported_object", message: "Текст из текстового поля извлечён как обычный текст.", location: "txbx")
                return [.span(InlineSpan(text: text, italic: true))]
            }
        }
        return []
    }

    private func imageToken(_ resolution: ImageResolution) -> InlineToken {
        switch resolution {
        case .image(let image): return .image(image)
        case .unsupported(let alt, let id): return .unsupported(kind: "image", alt: alt, diagnosticId: id)
        case .none: return .unsupported(kind: "image", alt: nil, diagnosticId: "image_corrupted")
        }
    }

    private func extractPlainText(_ node: XMLNode) -> String {
        var parts: [String] = []
        func walk(_ n: XMLNode) {
            if n.name == "t" { parts.append(n.stringValue) }
            else if n.name == "p" {
                for c in n.children { walk(c) }
                parts.append("\n")
                return
            }
            for c in n.children { walk(c) }
        }
        walk(node)
        return parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isAllowedLink(_ url: String) -> Bool {
        guard let scheme = URL(string: url)?.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto"].contains(scheme)
    }

    private func parseFieldHyperlink(_ instr: String) -> String? {
        let pattern = #"HYPERLINK\s+"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = instr as NSString
        guard let match = regex.firstMatch(in: instr, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    // MARK: - Tables

    private func parseTable(_ tbl: XMLNode) throws -> (TableBlock, Int) {
        var monoRuns = 0
        let tblPr = tbl.child("tblPr")
        let look = tblPr?.child("tblLook")
        let firstRowIsHeader = ["1", "true", "on"].contains(look?.attr("firstRow")?.lowercased() ?? "")
        let gridColumns = tbl.child("tblGrid")?.childrenNamed("gridCol").count ?? 0

        var rawRows: [(row: TableRow, isHeader: Bool, gridWidth: Int)] = []
        var verticalOrigins: [Int: (rowIndex: Int, cellIndex: Int)] = [:]
        var maxColumns = gridColumns

        for rowNode in tbl.childrenNamed("tr") {
            if Task.isCancelled { throw ParserError.cancelled }
            let isHeader = firstRowIsHeader || rowNode.child("trPr")?.child("tblHeader") != nil
            var cells: [TableCell] = []
            var gridCol = 0
            var newVerticalOrigins: [Int: (Int, Int)] = [:]

            for cellNode in rowNode.childrenNamed("tc") {
                let tcPr = cellNode.child("tcPr")
                let gridSpan = max(1, tcPr?.child("gridSpan")?.attr("val").flatMap(Int.init) ?? 1)
                let vMergeNode = tcPr?.child("vMerge")
                let vMergeVal = vMergeNode?.attr("val")?.lowercased()
                let isContinue = vMergeNode != nil && (vMergeVal == nil || vMergeVal == "continue" || vMergeVal == "1")

                if isContinue, let origin = verticalOrigins[gridCol], origin.rowIndex < rawRows.count, origin.cellIndex < rawRows[origin.rowIndex].row.cells.count {
                    let currentRow = rawRows.count
                    let originCell = rawRows[origin.rowIndex].row.cells[origin.cellIndex]
                    let oldSpan = originCell.rowSpan ?? 1
                    rawRows[origin.rowIndex].row.cells[origin.cellIndex].rowSpan = oldSpan + 1
                    newVerticalOrigins[gridCol] = (origin.rowIndex, origin.cellIndex)
                    _ = currentRow
                    gridCol += gridSpan
                    continue
                }

                let spans = try extractCellSpans(cellNode, monoRuns: &monoRuns)
                let rowSpan: Int? = (vMergeNode != nil && !isContinue) ? 1 : nil
                let cell = TableCell(spans: spans, colSpan: gridSpan > 1 ? gridSpan : nil, rowSpan: rowSpan)
                let cellIndex = cells.count
                cells.append(cell)
                if rowSpan != nil {
                    for offset in 0..<gridSpan {
                        newVerticalOrigins[gridCol + offset] = (rawRows.count, cellIndex)
                    }
                }
                gridCol += gridSpan
            }
            verticalOrigins = newVerticalOrigins
            maxColumns = max(maxColumns, gridCol)
            rawRows.append((TableRow(cells: cells), isHeader, gridCol))
        }

        guard let first = rawRows.first else {
            return (TableBlock(header: nil, rows: [], columnCount: max(1, gridColumns)), 0)
        }
        var header: TableRow?
        var rows: [TableRow]
        if first.isHeader {
            header = first.row
            rows = rawRows.dropFirst().map(\.row)
        } else {
            rows = rawRows.map(\.row)
        }
        // Ensure columnCount at least the maximum logical cell count.
        maxColumns = max(maxColumns, rawRows.map { $0.row.cells.reduce(0) { $0 + ($1.colSpan ?? 1) } }.max() ?? 0)
        return (TableBlock(header: header, rows: rows, columnCount: max(1, maxColumns)), monoRuns)
    }

    private func extractCellSpans(_ cellNode: XMLNode, monoRuns: inout Int) throws -> [InlineSpan] {
        var spans: [InlineSpan] = []
        var firstParagraph = true
        for child in cellNode.children {
            switch child.name {
            case "p":
                if !firstParagraph { spans.append(InlineSpan(text: "\n")) }
                firstParagraph = false
                let directProps = child.child("pPr").map(DocxStyles.parseParagraphProperties) ?? ParagraphProperties()
                let resolved = styles.resolvedParagraph(styleId: directProps.styleId, direct: directProps)
                var ctx = ExtractionContext()
                let tokens = extractTokens(from: child, paragraphStyleId: resolved.properties.styleId, link: nil, context: &ctx)
                let cellSpans = tokens.compactMap { token -> InlineSpan? in
                    switch token {
                    case .span(let span): return span
                    case .image: return InlineSpan(text: "[изображение]", italic: true)
                    case .unsupported(_, let alt, _): return InlineSpan(text: alt.map { "[\($0)]" } ?? "[объект]", italic: true)
                    }
                }.merged()
                monoRuns += ctx.monoRuns
                spans.append(contentsOf: cellSpans)
            case "tbl":
                diagnostics.add("unsupported_object", message: "Вложенная таблица преобразована в текст.", location: "table")
                let nested = child.descendants("t").map(\.stringValue).joined(separator: " ")
                if !nested.isEmpty {
                    if !firstParagraph { spans.append(InlineSpan(text: "\n")) }
                    firstParagraph = false
                    spans.append(InlineSpan(text: nested))
                }
            case "sdt":
                if let content = child.child("sdtContent") {
                    let nested = content.descendants("t").map(\.stringValue).joined(separator: " ")
                    if !nested.isEmpty {
                        if !firstParagraph { spans.append(InlineSpan(text: "\n")) }
                        firstParagraph = false
                        spans.append(InlineSpan(text: nested))
                    }
                }
            default:
                continue
            }
        }
        return spans.merged()
    }
}
