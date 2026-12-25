import Foundation
import EZSheetCore

final class HTMLNode {
    let name: String
    var attributes: [String: String]
    var children: [HTMLNode] = []
    var text: String

    init(name: String, attributes: [String: String] = [:], text: String = "") {
        self.name = name
        self.attributes = attributes
        self.text = text
    }

    var isText: Bool { name == "#text" }
    func attr(_ key: String) -> String? { attributes[key.lowercased()] }

    var rawText: String {
        if isText { return text }
        return text + children.map(\.rawText).joined()
    }

    func childElements(named name: String) -> [HTMLNode] {
        children.filter { !$0.isText && $0.name == name }
    }

    func firstElement(named name: String) -> HTMLNode? {
        if !isText && self.name == name { return self }
        for child in children {
            if let found = child.firstElement(named: name) { return found }
        }
        return nil
    }
}

enum HTMLTokenizer {
    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"
    ]
    private static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "details", "div", "dl", "fieldset", "figcaption", "figure",
        "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "main", "nav", "ol", "p", "pre",
        "section", "summary", "table", "ul"
    ]

    static func parse(_ html: String, maxDepth: Int = 256) throws -> HTMLNode {
        let chars = Array(html)
        let root = HTMLNode(name: "#document")
        var stack: [HTMLNode] = [root]
        var i = 0
        let n = chars.count

        func appendText(_ raw: String) {
            guard !raw.isEmpty else { return }
            stack.last?.children.append(HTMLNode(name: "#text", text: FormatText.decodeEntities(raw)))
        }

        func isNameChar(_ ch: Character) -> Bool {
            ch.isLetter || ch.isNumber || ch == ":" || ch == "-" || ch == "_"
        }

        func findSequence(_ sequence: String, from start: Int, caseInsensitive: Bool = true) -> Int? {
            let target = Array(caseInsensitive ? sequence.lowercased() : sequence)
            guard !target.isEmpty, start <= n - target.count else { return nil }
            var idx = start
            while idx <= n - target.count {
                var match = true
                for j in 0..<target.count {
                    let ch = chars[idx + j]
                    let normalized: Character = caseInsensitive && ch.isLetter ? Character(ch.lowercased()) : ch
                    if normalized != target[j] { match = false; break }
                }
                if match { return idx }
                idx += 1
            }
            return nil
        }

        func skipToGT(from start: Int) -> Int {
            var idx = start
            var quote: Character?
            while idx < n {
                let ch = chars[idx]
                if let q = quote {
                    if ch == q { quote = nil }
                } else if ch == "\"" || ch == "'" {
                    quote = ch
                } else if ch == ">" {
                    return idx + 1
                }
                idx += 1
            }
            return n
        }

        while i < n {
            if chars[i] != "<" {
                var j = i
                while j < n && chars[j] != "<" { j += 1 }
                appendText(String(chars[i..<j]))
                i = j
                continue
            }
            if i + 3 < n && chars[i] == "<" && chars[i + 1] == "!" && chars[i + 2] == "-" && chars[i + 3] == "-" {
                if let end = findSequence("-->", from: i + 4) {
                    i = end + 3
                } else {
                    i = n
                }
                continue
            }
            if i + 8 < n && String(chars[i..<min(n, i + 9)]).uppercased() == "<![CDATA[" {
                if let end = findSequence("]]>", from: i + 9, caseInsensitive: false) {
                    appendText(String(chars[(i + 9)..<end]))
                    i = end + 3
                } else {
                    i = n
                }
                continue
            }
            if i + 1 < n && (chars[i + 1] == "!" || chars[i + 1] == "?") {
                i = skipToGT(from: i + 2)
                continue
            }
            if i + 1 < n && chars[i + 1] == "/" {
                var j = i + 2
                while j < n && isNameChar(chars[j]) { j += 1 }
                let name = String(chars[(i + 2)..<j]).lowercased()
                i = skipToGT(from: j)
                if let index = stack.lastIndex(where: { !$0.isText && $0.name == name }), index > 0 {
                    stack.removeSubrange(index...)
                }
                continue
            }
            if i + 1 < n, chars[i + 1].isLetter {
                var j = i + 1
                while j < n && isNameChar(chars[j]) { j += 1 }
                let name = String(chars[(i + 1)..<j]).lowercased()
                i = j
                var attrs: [String: String] = [:]
                var selfClosing = false
                while i < n {
                    while i < n && chars[i].isWhitespace { i += 1 }
                    if i >= n { break }
                    if chars[i] == ">" { i += 1; break }
                    if chars[i] == "/" && i + 1 < n && chars[i + 1] == ">" {
                        selfClosing = true
                        i += 2
                        break
                    }
                    let nameStart = i
                    while i < n && !chars[i].isWhitespace && chars[i] != "=" && chars[i] != ">" && chars[i] != "/" { i += 1 }
                    if i == nameStart {
                        i += 1
                        continue
                    }
                    let attrName = String(chars[nameStart..<i]).lowercased()
                    while i < n && chars[i].isWhitespace { i += 1 }
                    var value = ""
                    if i < n && chars[i] == "=" {
                        i += 1
                        while i < n && chars[i].isWhitespace { i += 1 }
                        if i < n && (chars[i] == "\"" || chars[i] == "'") {
                            let quote = chars[i]
                            i += 1
                            let start = i
                            while i < n && chars[i] != quote { i += 1 }
                            value = String(chars[start..<min(i, n)])
                            if i < n { i += 1 }
                        } else {
                            let start = i
                            while i < n && !chars[i].isWhitespace && chars[i] != ">" { i += 1 }
                            value = String(chars[start..<i])
                        }
                    }
                    attrs[attrName] = FormatText.decodeEntities(value)
                    _ = nameStart
                }
                // Lightweight optional-close rules for malformed / optional-end-tag HTML.
                if let top = stack.last, !top.isText {
                    if name == "li" && top.name == "li" { stack.removeLast() }
                    else if name == "p" && top.name == "p" { stack.removeLast() }
                    else if blockTags.contains(name) && top.name == "p" { stack.removeLast() }
                    else if (name == "td" || name == "th") && (top.name == "td" || top.name == "th") { stack.removeLast() }
                    else if name == "tr" && (top.name == "tr" || top.name == "td" || top.name == "th") {
                        while let last = stack.last, !last.isText, ["tr", "td", "th"].contains(last.name) { stack.removeLast() }
                    }
                }
                let node = HTMLNode(name: name, attributes: attrs)
                stack.last?.children.append(node)
                if name == "script" || name == "style" {
                    if let close = findSequence("</\(name)", from: i) {
                        node.children.append(HTMLNode(name: "#text", text: String(chars[i..<close])))
                        i = skipToGT(from: close + 2 + name.count)
                    } else {
                        node.children.append(HTMLNode(name: "#text", text: String(chars[i..<n])))
                        i = n
                    }
                    continue
                }
                if !selfClosing && !voidElements.contains(name) {
                    if stack.count >= maxDepth { throw ParserError.limitExceeded("глубина HTML-документа") }
                    stack.append(node)
                }
                continue
            }
            appendText("<")
            i += 1
        }
        return root
    }
}

struct HTMLImageResource {
    let data: Data
    let mime: String
    let fileName: String?
    let width: Int?
    let height: Int?

    init(data: Data, mime: String, fileName: String? = nil, width: Int? = nil, height: Int? = nil) {
        self.data = data
        self.mime = mime
        self.fileName = fileName
        self.width = width
        self.height = height
    }
}

final class HTMLRenderer {
    private struct Style {
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var code = false
        var link: String?
        var baseline: Int?
    }

    private let options: DocumentImportOptions
    private let diagnostics: FormatDiagnosticBag
    private let footnotes: FormatFootnoteStore
    private let assets: FormatAssetStore
    private let imageResolver: ((String) -> HTMLImageResource?)?
    private let baseLocation: String?
    private var items: [ContentItem] = []

    private static let blockNames: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "details", "div", "dl", "dt", "dd", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "html",
        "img", "main", "nav", "ol", "p", "pre", "section", "summary", "table", "ul"
    ]
    private static let droppedNames: Set<String> = [
        "script", "style", "iframe", "object", "embed", "noscript", "template", "canvas", "svg", "audio", "video"
    ]

    init(
        options: DocumentImportOptions,
        diagnostics: FormatDiagnosticBag,
        footnotes: FormatFootnoteStore,
        assets: FormatAssetStore,
        imageResolver: ((String) -> HTMLImageResource?)? = nil,
        baseLocation: String? = nil
    ) {
        self.options = options
        self.diagnostics = diagnostics
        self.footnotes = footnotes
        self.assets = assets
        self.imageResolver = imageResolver
        self.baseLocation = baseLocation
    }

    static func documentTitle(_ root: HTMLNode) -> String? {
        guard let title = root.firstElement(named: "title") else { return nil }
        let value = collapseWhitespace(title.rawText).trimmed
        return value.isEmpty ? nil : value
    }

    func render(_ root: HTMLNode) -> [ContentItem] {
        if let body = root.firstElement(named: "body") {
            walkBlockChildren(body.children)
        } else {
            walkBlockChildren(root.children)
        }
        return items
    }

    private static func collapseWhitespace(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var result = ""
        result.reserveCapacity(text.count)
        var lastWasSpace = false
        for ch in text {
            if ch.isWhitespace {
                if !lastWasSpace {
                    result.append(" ")
                    lastWasSpace = true
                }
            } else {
                result.append(ch)
                lastWasSpace = false
            }
        }
        return result
    }

    private func walkBlockChildren(_ children: [HTMLNode]) {
        var inlineBuffer: [HTMLNode] = []
        func flushInline() {
            guard !inlineBuffer.isEmpty else { return }
            let spans = trimSpans(renderInline(inlineBuffer, style: Style()))
            inlineBuffer.removeAll()
            if !spans.plainText.trimmed.isEmpty {
                items.append(.block(.paragraph(spans)))
            }
        }
        for child in children {
            if child.isText {
                if child.text.trimmed.isEmpty { continue }
                inlineBuffer.append(child)
                continue
            }
            if Self.droppedNames.contains(child.name) {
                diagnostics.add("html_active_content_ignored", severity: .warning, message: "Активное содержимое или внешний медиа-объект <\(child.name)> не загружаются.", location: baseLocation)
                continue
            }
            if child.name == "head" || child.name == "title" || child.name == "meta" || child.name == "link" { continue }
            if Self.blockNames.contains(child.name) {
                flushInline()
                handleBlock(child)
            } else {
                inlineBuffer.append(child)
            }
        }
        flushInline()
    }

    private func handleBlock(_ node: HTMLNode) {
        switch node.name {
        case "html", "body", "main", "section", "article", "aside", "header", "footer", "nav", "figure", "figcaption", "details", "summary", "dl", "dt", "dd", "address", "fieldset":
            walkBlockChildren(node.children)
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(node.name.dropFirst()) ?? 1
            let text = trimSpans(renderInline(node.children, style: Style())).plainText.trimmed
            if !text.isEmpty { items.append(.heading(level: level, text: text)) }
        case "p":
            let meaningful = node.children.filter { child in
                if child.isText { return !child.text.trimmed.isEmpty }
                return child.name != "br"
            }
            if !meaningful.isEmpty && meaningful.allSatisfy({ !$0.isText && $0.name == "img" }) {
                for img in meaningful where !img.isText { appendImageBlock(img) }
                return
            }
            let spans = trimSpans(renderInline(node.children, style: Style()))
            if !spans.plainText.trimmed.isEmpty {
                items.append(.block(.paragraph(spans)))
            }
        case "pre":
            let codeNode = node.childElements(named: "code").first
            let raw = (codeNode ?? node).rawText
            var code = FormatText.normalizeText(raw, expandTabs: false)
            if code.hasPrefix("\n") { code.removeFirst() }
            var language: String?
            let classAttr = (codeNode?.attr("class") ?? node.attr("class")) ?? ""
            for token in classAttr.split(separator: " ") {
                let lower = token.lowercased()
                if lower.hasPrefix("language-") { language = String(token.dropFirst(9)); break }
                if lower.hasPrefix("lang-") { language = String(token.dropFirst(5)); break }
            }
            if !code.trimmed.isEmpty {
                items.append(.block(.code(text: code, language: language)))
            }
        case "blockquote":
            walkBlockChildren(node.children)
        case "ul":
            walkList(node, level: 0, ordered: false)
        case "ol":
            walkList(node, level: 0, ordered: true)
        case "table":
            if let table = makeTable(node) {
                items.append(.block(.table(table)))
            } else {
                diagnostics.add("html_table_empty", severity: .warning, message: "Пустая или некорректная таблица пропущена.", location: baseLocation)
            }
        case "img":
            appendImageBlock(node)
        case "math":
            let annotation = node.firstElement(named: "annotation")?.rawText.trimmed
            let text = annotation ?? node.rawText.trimmed
            if !text.isEmpty {
                items.append(.block(.equation(text: text, latex: annotation)))
            }
        case "hr":
            break
        case "form", "input", "button", "select", "textarea":
            diagnostics.add("html_form_ignored", severity: .warning, message: "Элементы форм не импортируются.", location: baseLocation)
            walkBlockChildren(node.children.filter { !$0.isText && $0.name != "input" })
        default:
            walkBlockChildren(node.children)
        }
    }

    private func walkList(_ node: HTMLNode, level: Int, ordered: Bool) {
        let clampedLevel = min(level, options.maxNestingDepth == 0 ? 0 : 6)
        if level > 6 {
            diagnostics.add("limit_exceeded", severity: .warning, message: "Вложенность списков ограничена 6 уровнями.", location: baseLocation)
        }
        for li in node.children where !li.isText && li.name == "li" {
            let inlineNodes = li.children.filter { child in
                if child.isText { return true }
                return child.name != "ul" && child.name != "ol"
            }
            let spans = trimSpans(renderInline(inlineNodes, style: Style()))
            if !spans.plainText.trimmed.isEmpty {
                let marker: String?
                if ordered {
                    marker = nil
                } else {
                    marker = clampedLevel == 0 ? "•" : (clampedLevel == 1 ? "◦" : "▪")
                }
                let item = ListItem(level: clampedLevel, marker: marker, spans: spans)
                items.append(.listItem(item, ordered: ordered))
            }
            for nested in li.children where !nested.isText && (nested.name == "ul" || nested.name == "ol") {
                walkList(nested, level: level + 1, ordered: nested.name == "ol")
            }
        }
    }

    private func appendImageBlock(_ node: HTMLNode) {
        let alt = node.attr("alt")
        let src = (node.attr("src") ?? "").trimmed
        if src.isEmpty {
            diagnostics.add("image_corrupted", message: "У изображения отсутствует источник.", location: baseLocation)
            items.append(.block(.unsupported(kind: "image", altText: alt, diagnosticId: "image_corrupted")))
            return
        }
        let lower = src.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("//") || lower.hasPrefix("data:") {
            diagnostics.add("md_asset_missing", message: "Внешние и встроенные data:-изображения не загружаются.", location: baseLocation)
            items.append(.block(.unsupported(kind: "image", altText: alt, diagnosticId: "html_image_unsupported")))
            return
        }
        guard let image = imageResolver?(src) else {
            diagnostics.add("md_asset_missing", message: "Локальное изображение «\(src)» не найдено в документе.", location: baseLocation)
            items.append(.block(.unsupported(kind: "image", altText: alt, diagnosticId: "md_asset_missing")))
            return
        }
        if let id = assets.add(data: image.data, mime: image.mime, fileName: image.fileName, width: image.width, height: image.height, location: baseLocation) {
            items.append(.block(.image(assetId: id, alt: alt, width: image.width, height: image.height)))
        } else {
            items.append(.block(.unsupported(kind: "image", altText: alt, diagnosticId: "image_too_large")))
        }
    }

    private func renderInline(_ nodes: [HTMLNode], style: Style) -> [InlineSpan] {
        var spans: [InlineSpan] = []
        func append(_ text: String, style: Style) {
            guard !text.isEmpty else { return }
            spans.append(InlineSpan(
                text: text,
                bold: style.bold ? true : nil,
                italic: style.italic ? true : nil,
                underline: style.underline ? true : nil,
                strike: style.strike ? true : nil,
                code: style.code ? true : nil,
                link: style.link,
                baseline: style.baseline
            ))
        }
        for node in nodes {
            if node.isText {
                append(Self.collapseWhitespace(node.text), style: style)
                continue
            }
            switch node.name {
            case "br":
                append("\n", style: style)
            case "strong", "b":
                var next = style; next.bold = true
                spans.append(contentsOf: renderInline(node.children, style: next))
            case "em", "i":
                var next = style; next.italic = true
                spans.append(contentsOf: renderInline(node.children, style: next))
            case "u", "ins":
                var next = style; next.underline = true
                spans.append(contentsOf: renderInline(node.children, style: next))
            case "s", "strike", "del":
                var next = style; next.strike = true
                spans.append(contentsOf: renderInline(node.children, style: next))
            case "code", "kbd", "samp", "tt":
                var next = style; next.code = true
                spans.append(contentsOf: renderInline(node.children, style: next))
            case "sub":
                var next = style; next.baseline = -1
                spans.append(contentsOf: renderInline(node.children, style: next))
            case "sup":
                var next = style; next.baseline = 1
                spans.append(contentsOf: renderInline(node.children, style: next))
            case "a":
                let href = (node.attr("href") ?? "").trimmed
                if href.hasPrefix("#") {
                    let target = String(href.dropFirst())
                    if footnotes.has(target) {
                        spans.append(footnotes.reference(target))
                    } else {
                        spans.append(contentsOf: renderInline(node.children, style: style))
                    }
                } else if let normalized = FormatText.normalizeURL(href) {
                    var next = style; next.link = normalized
                    spans.append(contentsOf: renderInline(node.children, style: next))
                } else {
                    if !href.isEmpty {
                        diagnostics.add("link_unsupported", severity: .warning, message: "Ссылка с неподдерживаемой схемой оставлена текстом.", location: baseLocation)
                    }
                    spans.append(contentsOf: renderInline(node.children, style: style))
                }
            case "img":
                let alt = node.attr("alt")?.trimmed ?? ""
                append(alt.isEmpty ? "[изображение]" : "[изображение: \(alt)]", style: style)
            case "math":
                let annotation = node.firstElement(named: "annotation")?.rawText
                append((annotation ?? node.rawText).trimmed, style: style)
            case "script", "style", "iframe", "object", "noscript", "template":
                diagnostics.add("html_active_content_ignored", severity: .warning, message: "Активное содержимое или внешний медиа-объект <\(node.name)> не загружаются.", location: baseLocation)
            case "input", "button", "select", "textarea":
                diagnostics.add("html_form_ignored", severity: .warning, message: "Элементы форм не импортируются.", location: baseLocation)
                spans.append(contentsOf: renderInline(node.children, style: style))
            default:
                spans.append(contentsOf: renderInline(node.children, style: style))
            }
        }
        return spans
    }

    private func trimSpans(_ spans: [InlineSpan]) -> [InlineSpan] {
        var result = spans.merged()
        if let first = result.first {
            var copy = first
            copy.text = String(copy.text.drop(while: { $0.isWhitespace }))
            result[0] = copy
        }
        if let last = result.last {
            var copy = last
            while let ch = copy.text.last, ch.isWhitespace { copy.text.removeLast() }
            result[result.count - 1] = copy
        }
        result = result.filter { !$0.text.isEmpty }
        // Avoid swallowing meaningful newlines between inline runs.
        for i in result.indices {
            result[i].text = result[i].text.replacingOccurrences(of: " \n ", with: "\n")
                .replacingOccurrences(of: " \n", with: "\n")
                .replacingOccurrences(of: "\n ", with: "\n")
        }
        return result.filter { !$0.text.isEmpty }
    }

    func makeTable(_ tableNode: HTMLNode) -> TableBlock? {
        var rows: [(cells: [TableCell], isHeader: Bool)] = []
        func collectRows(_ node: HTMLNode, inHeader: Bool) {
            for child in node.children where !child.isText {
                if child.name == "table" { continue }
                if child.name == "tr" {
                    let cells = child.children.filter { !$0.isText && ($0.name == "td" || $0.name == "th") }
                    var converted: [TableCell] = []
                    var allTH = !cells.isEmpty
                    for cell in cells {
                        if cell.name != "th" { allTH = false }
                        var inlineChildren = cell.children
                        if inlineChildren.contains(where: { !$0.isText && $0.name == "table" }) {
                            diagnostics.add("html_nested_table_flattened", severity: .warning, message: "Вложенная таблица упрощена до текста ячейки.", location: baseLocation)
                        }
                        // Nested lists inside table cells become plain text, tables are not rendered recursively here.
                        let spans = trimSpans(renderInline(inlineChildren, style: Style()))
                        let colSpan = max(1, min(1_000, Int(cell.attr("colspan") ?? "") ?? 1))
                        let rowSpan = max(1, min(1_000, Int(cell.attr("rowspan") ?? "") ?? 1))
                        converted.append(TableCell(
                            spans: spans,
                            colSpan: colSpan > 1 ? colSpan : nil,
                            rowSpan: rowSpan > 1 ? rowSpan : nil
                        ))
                        inlineChildren.removeAll()
                    }
                    if !converted.isEmpty {
                        rows.append((converted, inHeader || allTH))
                    }
                } else if ["thead", "tbody", "tfoot"].contains(child.name) {
                    collectRows(child, inHeader: inHeader || child.name == "thead")
                } else if child.name != "caption" && child.name != "colgroup" && child.name != "col" {
                    collectRows(child, inHeader: inHeader)
                }
            }
        }
        collectRows(tableNode, inHeader: false)
        guard !rows.isEmpty else { return nil }
        let header: TableRow?
        var bodyRows: [TableRow]
        if rows.first!.isHeader {
            header = TableRow(cells: rows.first!.cells)
            bodyRows = rows.dropFirst().map { TableRow(cells: $0.cells) }
        } else {
            header = nil
            bodyRows = rows.map { TableRow(cells: $0.cells) }
        }
        let columnCount = max(1, rows.map { row in row.cells.reduce(0) { $0 + ($1.colSpan ?? 1) } }.max() ?? 1)
        return TableBlock(header: header, rows: bodyRows, columnCount: columnCount)
    }

    static func parseTable(html: String, options: DocumentImportOptions, diagnostics: FormatDiagnosticBag, footnotes: FormatFootnoteStore, assets: FormatAssetStore) throws -> TableBlock? {
        let root = try HTMLTokenizer.parse(html, maxDepth: options.maxXMLDepth)
        guard let tableNode = root.firstElement(named: "table") else { return nil }
        let renderer = HTMLRenderer(options: options, diagnostics: diagnostics, footnotes: footnotes, assets: assets)
        return renderer.makeTable(tableNode)
    }
}

struct HTMLParser {
    static let decodeMetaRegex = try! NSRegularExpression(pattern: #"charset\s*=\s*["']?([A-Za-z0-9_\-]+)"#, options: [.caseInsensitive])

    func parse(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url)
        if data.count > options.maxTextBytes {
            throw ParserError.limitExceeded("размер HTML-файла")
        }
        let decoded = try FormatText.decode(data: data, forced: options.encoding)
        let diagnostics = FormatDiagnosticBag()
        let root = try HTMLTokenizer.parse(decoded.text, maxDepth: options.maxXMLDepth)
        let footnotes = FormatFootnoteStore()
        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        let renderer = HTMLRenderer(options: options, diagnostics: diagnostics, footnotes: footnotes, assets: assets, baseLocation: url.lastPathComponent)
        let items = renderer.render(root)
        if items.isEmpty { throw ParserError.emptyFile }
        try checkCharacterAndBlockLimits(text: decoded.text, items: items, options: options)
        let title = HTMLRenderer.documentTitle(root)
        let result = finalizeImport(
            format: .html,
            parserVersion: FormatRegistry.descriptor(for: .html).parserVersion,
            items: items,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            explicitTitle: title,
            footnotes: footnotes.resolvedFootnotes(),
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: data.sha256Hex,
            h1AsTopics: options.h1AsTopics
        )
        return result
    }
}
