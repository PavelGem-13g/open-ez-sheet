import Foundation
import EZSheetCore

struct FB2BinaryImage {
    let data: Data
    let mime: String
}

struct FB2Parser {

    func parse(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let lowerURL = url.lastPathComponent.lowercased()
        var data: Data
        if lowerURL.hasSuffix(".fb2.zip") {
            let archive: FormatZipArchive
            do {
                archive = try FormatZipArchive(url: url, options: options)
            } catch let error as ParserError {
                switch error {
                case .limitExceeded, .emptyFile:
                    throw error
                default:
                    throw ParserError.corruptedContainer
                }
            }
            let fb2Paths = archive.paths.filter { $0.lowercased().hasSuffix(".fb2") }
            guard fb2Paths.count == 1, let path = fb2Paths.first else {
                throw ParserError.unsupportedFormat("ZIP-архив должен содержать ровно один файл .fb2.")
            }
            data = try archive.data(for: path, maxBytes: options.maxFileBytes)
        } else {
            do {
                data = try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                throw ParserError.corruptedContainer
            }
            if data.isEmpty { throw ParserError.emptyFile }
            if data.count > options.maxFileBytes {
                throw ParserError.limitExceeded("размер файла FB2")
            }
        }
        return try parse(data: data, fallbackTitle: url.deletingPathExtension().lastPathComponent, sourceHash: (try? Data(contentsOf: url, options: .mappedIfSafe).sha256Hex) ?? data.sha256Hex, options: options)
    }

    private func parse(data: Data, fallbackTitle: String, sourceHash: String, options: DocumentImportOptions) throws -> ParseResult {
        let root = try FormatXMLParser.parse(data: data, partName: "fb2", maxBytes: options.maxFileBytes, maxDepth: options.maxXMLDepth)
        guard root.name == "FictionBook" || root.name == "fictionbook" else {
            throw ParserError.corruptedContainer
        }
        let diagnostics = FormatDiagnosticBag()
        let description = root.child("description")
        let titleInfo = description?.child("title-info")
        let bookTitle = titleInfo?.child("book-title")?.trimmedText
        var authors: [String] = []
        for author in titleInfo?.childrenNamed("author") ?? [] {
            let parts = ["first-name", "middle-name", "last-name"].compactMap { author.child($0)?.trimmedText }.filter { !$0.isEmpty }
            if !parts.isEmpty { authors.append(parts.joined(separator: " ")) }
        }
        var annotationBlocks: [Block] = []
        if let annotation = titleInfo?.child("annotation") {
            for p in annotation.descendants("p") {
                let text = p.stringValue.trimmed
                if !text.isEmpty { annotationBlocks.append(.paragraph([InlineSpan.plain(text)])) }
            }
        }
        var front: [Block] = []
        if let bookTitle, !bookTitle.isEmpty { front.append(.paragraph([InlineSpan(text: bookTitle, bold: true)])) }
        if !authors.isEmpty { front.append(.paragraph([InlineSpan.plain(authors.joined(separator: ", "))])) }
        front.append(contentsOf: annotationBlocks)

        // Collect binary images.
        var binaries: [String: FB2BinaryImage] = [:]
        for binaryNode in root.childrenNamed("binary") {
            guard let id = binaryNode.attr("id"), !id.isEmpty else { continue }
            let mime = (binaryNode.attr("content-type") ?? "application/octet-stream").lowercased()
            let raw = binaryNode.stringValue.filter { !$0.isWhitespace }
            guard let decoded = Data(base64Encoded: raw, options: [.ignoreUnknownCharacters]) else {
                diagnostics.add("image_corrupted", message: "Встроенное изображение FB2 «\(id)» повреждено.", location: id)
                continue
            }
            if decoded.isEmpty { continue }
            if decoded.count > options.maxImageBytes {
                diagnostics.add("image_too_large", message: "Встроенное изображение FB2 «\(id)» превышает лимит размера.", location: id)
                continue
            }
            binaries[id] = FB2BinaryImage(data: decoded, mime: mime)
        }

        // Notes.
        let footnotes = FormatFootnoteStore()
        for body in root.childrenNamed("body") where (body.attr("name") ?? "").lowercased() == "notes" {
            for section in body.childrenNamed("section") {
                guard let id = section.attr("id"), !id.isEmpty else { continue }
                let text = section.childrenNamed("p").map { $0.stringValue.trimmed }.filter { !$0.isEmpty }.joined(separator: " ")
                if !text.isEmpty { footnotes.define(id, text: text) }
            }
            for noteSection in body.descendants("section") {
                guard let id = noteSection.attr("id"), !id.isEmpty, footnotes.has(id) == false else { continue }
                let text = noteSection.childrenNamed("p").map { $0.stringValue.trimmed }.filter { !$0.isEmpty }.joined(separator: " ")
                if !text.isEmpty { footnotes.define(id, text: text) }
            }
        }

        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        let renderer = FB2Renderer(
            binaries: binaries,
            footnotes: footnotes,
            assets: assets,
            diagnostics: diagnostics,
            options: options
        )
        var items: [ContentItem] = []
        var hasBody = false
        for body in root.childrenNamed("body") {
            let name = (body.attr("name") ?? "").lowercased()
            if name == "notes" { continue }
            hasBody = true
            let sections = body.childrenNamed("section")
            let bodyHasTitles = sections.contains { $0.child("title") != nil }
            for child in body.children {
                switch child.name {
                case "title":
                    if !bodyHasTitles {
                        let text = child.childrenNamed("p").map(\.trimmedText).filter { !$0.isEmpty }.joined(separator: " ")
                        if !text.isEmpty, sections.isEmpty {
                            items.append(.heading(level: 1, text: text))
                        }
                    }
                case "section":
                    items.append(contentsOf: renderer.renderSection(child, depth: 0, isTopLevel: true))
                case "epigraph", "cite":
                    items.append(contentsOf: renderer.renderPlainContainer(child))
                case "image":
                    if let block = renderer.renderImage(child) {
                        items.append(.block(block))
                    }
                default:
                    if let contents = renderer.renderBlockNode(child, depth: 0) {
                        items.append(contentsOf: contents)
                    }
                }
            }
        }
        if !hasBody || items.isEmpty { throw ParserError.emptyFile }
        let fullText = items.map(\.plainText).joined(separator: "\n")
        try checkCharacterAndBlockLimits(text: fullText, items: items, options: options)

        return finalizeImport(
            format: .fb2,
            parserVersion: FormatRegistry.descriptor(for: .fb2).parserVersion,
            items: items,
            fallbackTitle: fallbackTitle,
            explicitTitle: bookTitle,
            explicitSubtitle: authors.isEmpty ? nil : authors.joined(separator: ", "),
            frontMatterOverride: front.isEmpty ? nil : front,
            footnotes: footnotes.resolvedFootnotes(),
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: sourceHash,
            h1AsTopics: options.h1AsTopics
        )
    }
}

private final class FB2Renderer {
    let binaries: [String: FB2BinaryImage]
    let footnotes: FormatFootnoteStore
    let assets: FormatAssetStore
    let diagnostics: FormatDiagnosticBag
    let options: DocumentImportOptions

    init(
        binaries: [String: FB2BinaryImage],
        footnotes: FormatFootnoteStore,
        assets: FormatAssetStore,
        diagnostics: FormatDiagnosticBag,
        options: DocumentImportOptions
    ) {
        self.binaries = binaries
        self.footnotes = footnotes
        self.assets = assets
        self.diagnostics = diagnostics
        self.options = options
    }

    func renderSection(_ section: FormatXMLNode, depth: Int, isTopLevel: Bool) -> [ContentItem] {
        if Task.isCancelled { return [] }
        var items: [ContentItem] = []
        if let title = section.child("title") {
            let text = title.childrenNamed("p").map(\.trimmedText).filter { !$0.isEmpty }.joined(separator: " ")
            if !text.isEmpty {
                let level = isTopLevel ? 1 : min(3, depth + 1)
                items.append(.heading(level: level, text: text))
            }
        } else if section.attr("id").flatMap({ footnotes.has($0) }) == true {
            return items
        }
        for child in section.children {
            if child.name == "title" { continue }
            if child.name == "section" {
                items.append(contentsOf: renderSection(child, depth: depth + 1, isTopLevel: false))
                continue
            }
            if let rendered = renderBlockNode(child, depth: depth) {
                items.append(contentsOf: rendered)
            }
        }
        return items
    }

    func renderPlainContainer(_ node: FormatXMLNode) -> [ContentItem] {
        var items: [ContentItem] = []
        for child in node.children {
            if let rendered = renderBlockNode(child, depth: 0) {
                items.append(contentsOf: rendered)
            }
        }
        return items
    }

    func renderBlockNode(_ node: FormatXMLNode, depth: Int) -> [ContentItem]? {
        switch node.name {
        case "p":
            let spans = trimSpans(normalizeInline(renderInline(node.segments)))
            if !spans.plainText.trimmed.isEmpty {
                return [.block(.paragraph(spans))]
            }
            return nil
        case "subtitle":
            let text = renderInline(node.segments).plainText.trimmed
            if !text.isEmpty { return [.heading(level: min(3, depth + 2), text: text)] }
            return nil
        case "empty-line":
            return nil
        case "poem":
            return renderPoem(node)
        case "stanza":
            return renderPoem(node)
        case "v":
            let spans = trimSpans(normalizeInline(renderInline(node.segments)))
            if !spans.plainText.trimmed.isEmpty { return [.block(.paragraph(spans))] }
            return nil
        case "cite", "epigraph", "annotation":
            var items: [ContentItem] = []
            for child in node.children {
                if let rendered = renderBlockNode(child, depth: depth) { items.append(contentsOf: rendered) }
            }
            return items
        case "text-author":
            let spans = normalizeInline(renderInline(node.segments).map { span in
                var copy = span
                copy.italic = true
                return copy
            })
            if !spans.plainText.trimmed.isEmpty { return [.block(.paragraph(spans))] }
            return nil
        case "code":
            let text = FormatText.normalizeText(node.stringValue, expandTabs: false)
            if !text.trimmed.isEmpty { return [.block(.code(text: text, language: nil))] }
            return nil
        case "table":
            if let table = renderTable(node) { return [.block(.table(table))] }
            return nil
        case "image":
            if let block = renderImage(node) { return [.block(block)] }
            return nil
        case "section":
            return renderSection(node, depth: depth + 1, isTopLevel: false)
        default:
            let text = node.stringValue.trimmed
            if !text.isEmpty {
                diagnostics.add("fb2_unsupported_tag", severity: .warning, message: "Тег FB2 <\(node.name)> упрощён до текста.", location: "fb2")
                return [.block(.paragraph([InlineSpan.plain(text)]))]
            }
            return nil
        }
    }

    private func renderPoem(_ node: FormatXMLNode) -> [ContentItem] {
        var items: [ContentItem] = []
        let verses = node.descendants("v")
        if !verses.isEmpty {
            var lines: [String] = []
            for v in verses {
                let text = renderInline(v.segments).plainText.trimmed
                if !text.isEmpty { lines.append(text) }
            }
            if !lines.isEmpty {
                items.append(.block(.paragraph([InlineSpan.plain(lines.joined(separator: "\n"))])))
            }
        }
        for child in node.children where child.name == "title" || child.name == "subtitle" || child.name == "text-author" || child.name == "epigraph" {
            if let rendered = renderBlockNode(child, depth: 0) { items.append(contentsOf: rendered) }
        }
        return items
    }

    func renderTable(_ node: FormatXMLNode) -> TableBlock? {
        var rows: [TableRow] = []
        var header: TableRow?
        func collect(_ parent: FormatXMLNode) {
            for child in parent.children {
                if child.name == "tr" {
                    var cells: [TableCell] = []
                    var allHeader = true
                    for cell in child.children where cell.name == "td" || cell.name == "th" {
                        if cell.name != "th" { allHeader = false }
                        let spans = trimSpans(normalizeInline(renderInline(cell.segments)))
                        let colSpan = max(1, min(1_000, Int(cell.attr("colspan") ?? "") ?? 1))
                        let rowSpan = max(1, min(1_000, Int(cell.attr("rowspan") ?? "") ?? 1))
                        cells.append(TableCell(spans: spans, colSpan: colSpan > 1 ? colSpan : nil, rowSpan: rowSpan > 1 ? rowSpan : nil))
                    }
                    if !cells.isEmpty {
                        let row = TableRow(cells: cells)
                        if allHeader && header == nil { header = row } else { rows.append(row) }
                    }
                }
            }
        }
        collect(node)
        guard !rows.isEmpty || header != nil else { return nil }
        let cols = max(1, ([header].compactMap { $0 } + rows).map { row in row.cells.reduce(0) { $0 + ($1.colSpan ?? 1) } }.max() ?? 1)
        return TableBlock(header: header, rows: rows, columnCount: cols)
    }

    func renderImage(_ node: FormatXMLNode) -> Block? {
        let href = (node.attr("href") ?? "").trimmed
        let target = href.hasPrefix("#") ? String(href.dropFirst()) : href
        let alt = node.attr("alt") ?? node.attr("title") ?? (target.isEmpty ? nil : target)
        if target.isEmpty || target.contains("://") || target.hasPrefix("//") {
            diagnostics.add("md_asset_missing", severity: .warning, message: "Внешнее изображение FB2 не загружается.", location: "fb2")
            return .unsupported(kind: "image", altText: alt, diagnosticId: "md_asset_missing")
        }
        guard let binary = binaries[target] else {
            diagnostics.add("md_asset_missing", severity: .warning, message: "Изображение FB2 «\(target)» не найдено среди <binary>.", location: "fb2")
            return .unsupported(kind: "image", altText: alt, diagnosticId: "md_asset_missing")
        }
        guard let id = assets.add(data: binary.data, mime: binary.mime, fileName: target, location: "fb2") else {
            return .unsupported(kind: "image", altText: alt, diagnosticId: "image_too_large")
        }
        return .image(assetId: id, alt: alt, width: nil, height: nil)
    }

    private func renderInline(_ segments: [FormatXMLSegment], style base: FB2InlineStyle = FB2InlineStyle()) -> [InlineSpan] {
        var spans: [InlineSpan] = []
        func append(_ text: String, style: FB2InlineStyle) {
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
        func walk(_ segments: [FormatXMLSegment], style: FB2InlineStyle) {
            for segment in segments {
                switch segment {
                case .text(let value):
                    append(FormatText.decodeEntities(value), style: style)
                case .element(let node):
                    switch node.name {
                    case "emphasis":
                        var next = style; next.italic = true
                        walk(node.segments, style: next)
                    case "strong":
                        var next = style; next.bold = true
                        walk(node.segments, style: next)
                    case "strikethrough":
                        var next = style; next.strike = true
                        walk(node.segments, style: next)
                    case "sub":
                        var next = style; next.baseline = -1
                        walk(node.segments, style: next)
                    case "sup":
                        var next = style; next.baseline = 1
                        walk(node.segments, style: next)
                    case "code":
                        var next = style; next.code = true
                        walk(node.segments, style: next)
                    case "a":
                        let href = (node.attr("href") ?? "").trimmed
                        let type = (node.attr("type") ?? "").lowercased()
                        if href.hasPrefix("#") {
                            let target = String(href.dropFirst())
                            if footnotes.has(target) {
                                spans.append(footnotes.reference(target))
                            } else {
                                if type.contains("note") {
                                    diagnostics.add("md_asset_missing", severity: .warning, message: "Сноска FB2 «\(target)» не найдена.", location: "fb2")
                                }
                                walk(node.segments, style: style)
                            }
                        } else if let normalized = FormatText.normalizeURL(href) {
                            var next = style; next.link = normalized
                            walk(node.segments, style: next)
                        } else {
                            if !href.isEmpty {
                                diagnostics.add("link_unsupported", severity: .warning, message: "Ссылка с неподдерживаемой схемой оставлена текстом.", location: "fb2")
                            }
                            walk(node.segments, style: style)
                        }
                    case "image":
                        let alt = node.attr("alt") ?? "[изображение]"
                        diagnostics.add("unsupported_object", severity: .warning, message: "Встроенное изображение внутри абзаца FB2 заменено текстом.", location: "fb2")
                        append("[изображение: \(alt)]", style: style)
                    case "br":
                        append("\n", style: style)
                    case "style":
                        let name = (node.attr("name") ?? "").lowercased()
                        var next = style
                        if name.contains("strong") || name.contains("bold") { next.bold = true }
                        if name.contains("emphasis") || name.contains("italic") { next.italic = true }
                        walk(node.segments, style: next)
                    case "p":
                        if spans.last != nil && spans.last?.text.hasSuffix("\n") != true {
                            // Skip nested paragraph weirdness; keep text.
                        }
                        walk(node.segments, style: style)
                    default:
                        if node.children.isEmpty {
                            append(FormatText.decodeEntities(node.text), style: style)
                        } else {
                            walk(node.segments, style: style)
                        }
                    }
                }
            }
        }
        walk(segments, style: base)
        return normalizeInline(spans)
    }

    private func trimSpans(_ spans: [InlineSpan]) -> [InlineSpan] {
        var result = spans
        while let first = result.first, first.text.isEmpty { result.removeFirst() }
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
        return result.filter { !$0.text.isEmpty }
    }
}

private struct FB2InlineStyle {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var code = false
    var link: String?
    var baseline: Int?
}
