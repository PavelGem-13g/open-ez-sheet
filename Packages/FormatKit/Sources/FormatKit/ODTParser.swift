import Foundation
import EZSheetCore

struct ODTStyleInfo {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var monospace = false
    var headingLevel: Int?
}

struct ODTInlineStyle {
    var info = ODTStyleInfo()
    var link: String?
    var baseline: Int?

    func merging(_ other: ODTStyleInfo) -> ODTInlineStyle {
        var copy = self
        copy.info = ODTStyleSheet.merge(copy.info, other)
        return copy
    }
}

final class ODTStyleSheet {
    private struct Entry {
        var family: String
        var parent: String?
        var props: ODTStyleInfo
    }
    private var raw: [String: Entry] = [:]
    private var defaultParagraph = ODTStyleInfo()

    static func merge(_ base: ODTStyleInfo, _ override: ODTStyleInfo) -> ODTStyleInfo {
        ODTStyleInfo(
            bold: base.bold || override.bold,
            italic: base.italic || override.italic,
            underline: base.underline || override.underline,
            strike: base.strike || override.strike,
            monospace: base.monospace || override.monospace,
            headingLevel: override.headingLevel ?? base.headingLevel
        )
    }

    func resolveText(_ name: String?) -> ODTStyleInfo {
        resolve(name, visited: [])
    }

    func resolveParagraph(_ name: String?) -> ODTStyleInfo {
        Self.merge(defaultParagraph, resolve(name, visited: []))
    }

    private func resolve(_ name: String?, visited: Set<String>) -> ODTStyleInfo {
        guard let name, !name.isEmpty, let entry = raw[name] else { return ODTStyleInfo() }
        if visited.contains(name) { return entry.props }
        var info = entry.props
        var next = visited
        next.insert(name)
        if let parent = entry.parent {
            let parentInfo = resolve(parent, visited: next)
            info = Self.merge(parentInfo, info)
        }
        return info
    }

    func collect(from root: FormatXMLNode?) {
        guard let root else { return }
        for node in root.descendants("style") {
            guard let name = node.attr("name"), !name.isEmpty else { continue }
            let family = node.attr("family") ?? ""
            let parent = node.attr("parent-style-name")
            var info = Self.properties(from: node)
            let lowerName = name.lowercased()
            if family == "paragraph" || family.isEmpty {
                if info.headingLevel == nil && (lowerName.contains("heading") || lowerName.contains("заголовок") || lowerName.contains("title")) {
                    if let digit = lowerName.last, let d = Int(String(digit)), d >= 1, d <= 6 {
                        info.headingLevel = d
                    }
                }
                if lowerName.contains("preformatted") || lowerName.contains("code") || lowerName.contains("source") || lowerName.contains("mono") {
                    info.monospace = true
                }
            }
            raw[name] = Entry(family: family, parent: parent, props: info)
        }
        for node in root.descendants("default-style") where node.attr("family") == "paragraph" {
            let props = Self.properties(from: node)
            defaultParagraph = Self.merge(defaultParagraph, props)
        }
    }

    static func properties(from node: FormatXMLNode) -> ODTStyleInfo {
        var info = ODTStyleInfo()
        for child in node.children {
            if child.name == "text-properties" {
                if let weight = child.attr("font-weight")?.lowercased() {
                    if weight == "bold" || weight.contains("bold") || (Int(weight) ?? 0) >= 600 { info.bold = true }
                }
                if let style = child.attr("font-style")?.lowercased(), style == "italic" || style == "oblique" {
                    info.italic = true
                }
                if let underline = child.attr("text-underline-style")?.lowercased(), !underline.isEmpty, underline != "none" {
                    info.underline = true
                }
                if let lineThrough = child.attr("text-line-through-style")?.lowercased(), !lineThrough.isEmpty, lineThrough != "none" {
                    info.strike = true
                }
                if let pitch = child.attr("font-pitch")?.lowercased(), pitch == "fixed" {
                    info.monospace = true
                }
                if let family = (child.attr("font-family") ?? child.attr("font-name"))?.lowercased() {
                    if family.contains("mono") || family.contains("courier") || family.contains("consolas") || family.contains("menlo") || family.contains("typewriter") || family.contains("source code") {
                        info.monospace = true
                    }
                }
            }
            if child.name == "paragraph-properties" {
                if let outline = child.attr("outline-level"), let level = Int(outline) {
                    info.headingLevel = level
                }
            }
        }
        return info
    }
}

struct ODTParser {
    func parse(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let archive: FormatZipArchive
        do {
            archive = try FormatZipArchive(url: url, options: options)
        } catch let error as ParserError {
            switch error {
            case .macroEnabled, .encrypted, .limitExceeded, .emptyFile:
                throw error
            default:
                throw ParserError.corruptedContainer
            }
        }
        let lowerPaths = archive.paths.map { $0.lowercased() }
        if lowerPaths.contains(where: { $0.hasPrefix("basic/") || $0.hasPrefix("scripts/") || $0.hasPrefix("macros/") || $0.contains("macro-enabled") }) {
            throw ParserError.macroEnabled
        }
        if archive.contains("META-INF/manifest.xml") {
            if let manifest = try? archive.text(for: "META-INF/manifest.xml", maxBytes: options.maxXMLBytes),
               manifest.lowercased().contains("encryption-data") {
                throw ParserError.encrypted
            }
        }
        guard archive.contains("mimetype"),
              let mimetype = try? archive.text(for: "mimetype", maxBytes: 4096).trimmed,
              !mimetype.isEmpty else {
            throw ParserError.corruptedContainer
        }
        guard mimetype == "application/vnd.oasis.opendocument.text" else {
            throw ParserError.unsupportedFormat("Документы ODF этого типа не поддерживаются. Поддерживается только OpenDocument Text (.odt).")
        }
        guard archive.contains("content.xml") else { throw ParserError.missingMainPart }

        let diagnostics = FormatDiagnosticBag()
        let stylesRoot: FormatXMLNode?
        if archive.contains("styles.xml") {
            let stylesData = try archive.data(for: "styles.xml", maxBytes: options.maxXMLBytes)
            stylesRoot = try FormatXMLParser.parse(data: stylesData, partName: "styles.xml", maxBytes: options.maxXMLBytes, maxDepth: options.maxXMLDepth)
        } else {
            stylesRoot = nil
        }
        let contentData = try archive.data(for: "content.xml", maxBytes: options.maxXMLBytes)
        let contentRoot = try FormatXMLParser.parse(data: contentData, partName: "content.xml", maxBytes: options.maxXMLBytes, maxDepth: options.maxXMLDepth)

        let styleSheet = ODTStyleSheet()
        styleSheet.collect(from: stylesRoot)
        styleSheet.collect(from: contentRoot)

        var footnoteTexts: [String: String] = [:]
        for note in contentRoot.descendants("note") {
            guard let id = note.attr("id"), !id.isEmpty else { continue }
            let bodyNode = note.firstDescendant("note-body")
            let body = FormatText.normalizeText((bodyNode ?? note).stringValue).trimmed
            if !body.isEmpty { footnoteTexts[id] = body }
        }
        let footnotes = FormatFootnoteStore(texts: footnoteTexts)
        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        let images = ODTImageResolver(archive: archive, assets: assets, diagnostics: diagnostics, options: options)

        let rootText: FormatXMLNode
        if let body = contentRoot.firstDescendant("body"),
           let textNode = body.children.first(where: { $0.name == "text" }) {
            rootText = textNode
        } else if let textNode = contentRoot.firstDescendant("text") {
            rootText = textNode
        } else {
            throw ParserError.missingMainPart
        }

        let renderer = ODTRenderer(
            styles: styleSheet,
            contentRoot: contentRoot,
            images: images,
            footnotes: footnotes,
            diagnostics: diagnostics,
            options: options
        )
        let items = renderer.render(rootText)
        if items.isEmpty { throw ParserError.emptyFile }
        let fullText = items.map(\.plainText).joined(separator: "\n")
        try checkCharacterAndBlockLimits(text: fullText, items: items, options: options)

        var explicitTitle: String?
        var explicitSubtitle: String?
        var frontMatterOverride: [Block]?
        if archive.contains("meta.xml"),
           let metaData = try? archive.data(for: "meta.xml", maxBytes: options.maxXMLBytes),
           let meta = try? FormatXMLParser.parse(data: metaData, partName: "meta.xml", maxBytes: options.maxXMLBytes, maxDepth: options.maxXMLDepth) {
            let metaNode = meta.firstDescendant("meta")
            let title = metaNode?.descendants("title").first?.trimmedText
            if let title, !title.isEmpty { explicitTitle = title }
            var subtitleParts: [String] = []
            if let creator = metaNode?.descendants("initial-creator").first?.trimmedText, !creator.isEmpty {
                subtitleParts.append(creator)
            } else if let creator = metaNode?.descendants("creator").first?.trimmedText, !creator.isEmpty {
                subtitleParts.append(creator)
            }
            if let date = metaNode?.descendants("creation-date").first?.trimmedText, !date.isEmpty {
                subtitleParts.append(String(date.prefix(10)))
            }
            if !subtitleParts.isEmpty { explicitSubtitle = subtitleParts.joined(separator: " · ") }
            var front: [Block] = []
            if let title, !title.isEmpty { front.append(.paragraph([InlineSpan(text: title, bold: true)])) }
            if !subtitleParts.isEmpty { front.append(.paragraph([InlineSpan.plain(subtitleParts.joined(separator: " · "))])) }
            if !front.isEmpty { frontMatterOverride = front }
        }

        let sourceHash = (try? Data(contentsOf: url, options: .mappedIfSafe).sha256Hex) ?? url.lastPathComponent.sha256Hex
        return finalizeImport(
            format: .odt,
            parserVersion: FormatRegistry.descriptor(for: .odt).parserVersion,
            items: items,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            explicitTitle: explicitTitle,
            explicitSubtitle: explicitSubtitle,
            frontMatterOverride: frontMatterOverride,
            footnotes: footnotes.resolvedFootnotes(),
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: sourceHash,
            h1AsTopics: options.h1AsTopics
        )
    }
}

private final class ODTImageResolver {
    let archive: FormatZipArchive
    let assets: FormatAssetStore
    let diagnostics: FormatDiagnosticBag
    let options: DocumentImportOptions

    init(archive: FormatZipArchive, assets: FormatAssetStore, diagnostics: FormatDiagnosticBag, options: DocumentImportOptions) {
        self.archive = archive
        self.assets = assets
        self.diagnostics = diagnostics
        self.options = options
    }

    func resolve(href: String, alt: String?) -> Block {
        let raw = href.trimmed
        if raw.isEmpty || raw.contains("://") || raw.hasPrefix("//") || raw.lowercased().hasPrefix("file:") {
            diagnostics.add("md_asset_missing", severity: .warning, message: "Внешнее изображение «\(raw)» не загружается.", location: "odt")
            return .unsupported(kind: "image", altText: alt ?? raw, diagnosticId: "md_asset_missing")
        }
        let cleaned = (raw.removingPercentEncoding ?? raw)
        guard let path = FormatZipArchive.normalizePath(cleaned), archive.contains(path) else {
            diagnostics.add("md_asset_missing", severity: .warning, message: "Изображение «\(raw)» не найдено в архиве.", location: "odt")
            return .unsupported(kind: "image", altText: alt ?? raw, diagnosticId: "md_asset_missing")
        }
        do {
            let data = try archive.data(for: path, maxBytes: options.maxImageBytes)
            if data.count > options.maxImageBytes {
                diagnostics.add("image_too_large", message: "Изображение превышает лимит размера.", location: path)
                return .unsupported(kind: "image", altText: alt ?? raw, diagnosticId: "image_too_large")
            }
            let mime = FormatText.mimeType(forPath: path)
            guard let id = assets.add(data: data, mime: mime, fileName: (path as NSString).lastPathComponent, location: path) else {
                return .unsupported(kind: "image", altText: alt ?? raw, diagnosticId: "image_too_large")
            }
            return .image(assetId: id, alt: alt, width: nil, height: nil)
        } catch let error as ParserError {
            if case .limitExceeded = error {
                diagnostics.add("image_too_large", message: "Изображение превышает лимит размера.", location: path)
                return .unsupported(kind: "image", altText: alt ?? raw, diagnosticId: "image_too_large")
            }
            diagnostics.add("image_corrupted", message: "Не удалось прочитать изображение «\(raw)».", location: path)
            return .unsupported(kind: "image", altText: alt ?? raw, diagnosticId: "image_corrupted")
        } catch {
            diagnostics.add("image_corrupted", message: "Не удалось прочитать изображение «\(raw)».", location: path)
            return .unsupported(kind: "image", altText: alt ?? raw, diagnosticId: "image_corrupted")
        }
    }
}

private final class ODTRenderer {
    let styles: ODTStyleSheet
    let contentRoot: FormatXMLNode
    let images: ODTImageResolver
    let footnotes: FormatFootnoteStore
    let diagnostics: FormatDiagnosticBag
    let options: DocumentImportOptions
    private var items: [ContentItem] = []

    init(
        styles: ODTStyleSheet,
        contentRoot: FormatXMLNode,
        images: ODTImageResolver,
        footnotes: FormatFootnoteStore,
        diagnostics: FormatDiagnosticBag,
        options: DocumentImportOptions
    ) {
        self.styles = styles
        self.contentRoot = contentRoot
        self.images = images
        self.footnotes = footnotes
        self.diagnostics = diagnostics
        self.options = options
    }

    func render(_ root: FormatXMLNode) -> [ContentItem] {
        walkBlocks(root.children)
        return items
    }

    private func walkBlocks(_ children: [FormatXMLNode]) {
        for child in children {
            if Task.isCancelled { return }
            switch child.name {
            case "h":
                let level = headingLevel(child)
                let text = renderInline(child.segments, style: baseStyle(for: child)).plainText.trimmed
                if !text.isEmpty { items.append(.heading(level: level, text: text)) }
            case "p":
                handleParagraph(child)
            case "list":
                walkList(child, level: 0)
            case "table":
                if let table = makeTable(child) {
                    items.append(.block(.table(table)))
                }
            case "section":
                walkBlocks(child.children)
            case "frame":
                if let block = handleFrame(child) { items.append(.block(block)) }
            case "image":
                if let href = child.attr("href") {
                    items.append(.block(images.resolve(href: href, alt: child.attr("name"))))
                }
            case "table-of-content", "alphabetical-index", "illustration-index", "bibliography", "object-index", "user-index":
                diagnostics.add("odt_toc_ignored", severity: .info, message: "Поле оглавления ODT пропущено, чтобы не дублировать содержимое.", location: "content.xml")
            case "soft-page-break", "bookmark", "bookmark-start", "bookmark-end":
                break
            case "sequence-decls", "variable-decls", "user-field-decls", "tracked-changes", "forms":
                break
            case "s", "tab", "line-break", "a", "note":
                var spans: [InlineSpan] = []
                var blocks: [Block] = []
                collectInline([.element(child)], style: ODTInlineStyle(), spans: &spans, blocks: &blocks)
                if !spans.plainText.trimmed.isEmpty {
                    items.append(.block(.paragraph(normalizeInline(spans))))
                }
                for block in blocks { items.append(.block(block)) }
            default:
                if !child.children.isEmpty {
                    walkBlocks(child.children)
                }
            }
        }
    }

    private func headingLevel(_ node: FormatXMLNode) -> Int {
        if let outline = node.attr("outline-level"), let level = Int(outline) {
            return min(3, max(1, level))
        }
        if let level = styles.resolveParagraph(node.attr("style-name")).headingLevel {
            return min(3, max(1, level))
        }
        return 1
    }

    private func baseStyle(for node: FormatXMLNode) -> ODTInlineStyle {
        ODTInlineStyle(info: styles.resolveParagraph(node.attr("style-name")))
    }

    private func handleParagraph(_ node: FormatXMLNode) {
        let paragraphInfo = styles.resolveParagraph(node.attr("style-name"))
        let base = ODTInlineStyle(info: paragraphInfo)
        let onlyInline = node.children.allSatisfy { child in
            ["span", "s", "tab", "line-break", "a", "note", "bookmark", "bookmark-start", "bookmark-end", "soft-page-break", "ruby"].contains(child.name) && child.name != "note"
        }
        if paragraphInfo.monospace && onlyInline {
            let code = rawCodeText(node)
            if !code.trimmed.isEmpty {
                items.append(.block(.code(text: code, language: nil)))
                return
            }
        }
        var spans: [InlineSpan] = []
        var blocks: [Block] = []
        collectInline(node.segments, style: base, spans: &spans, blocks: &blocks)
        let normalized = trimOuterWhitespace(normalizeInline(spans))
        if !normalized.plainText.trimmed.isEmpty {
            items.append(.block(.paragraph(normalized)))
        }
        for block in blocks { items.append(.block(block)) }
    }

    private func rawCodeText(_ node: FormatXMLNode) -> String {
        var current = ""
        func walkSegments(_ segments: [FormatXMLSegment]) {
            for segment in segments {
                switch segment {
                case .text(let value):
                    current += FormatText.decodeEntities(value)
                case .element(let child):
                    if child.name == "line-break" { current += "\n" }
                    else if child.name == "tab" { current += "\t" }
                    else if child.name == "s" {
                        let count = max(1, min(100, Int(child.attr("c") ?? "") ?? 1))
                        current += String(repeating: " ", count: count)
                    } else if child.name == "span" {
                        walkSegments(child.segments)
                    }
                }
            }
        }
        walkSegments(node.segments)
        return FormatText.normalizeText(current, expandTabs: false)
    }

    private func collectInline(_ segments: [FormatXMLSegment], style base: ODTInlineStyle, spans: inout [InlineSpan], blocks: inout [Block]) {
        for segment in segments {
            if Task.isCancelled { return }
            guard case .element(let child) = segment else {
                if case .text(let value) = segment {
                    appendText(value, style: base, spans: &spans)
                }
                continue
            }
            switch child.name {
            case "span":
                let info = styles.resolveText(child.attr("style-name"))
                let merged = base.merging(info)
                collectInline(child.segments, style: merged, spans: &spans, blocks: &blocks)
            case "s":
                let count = max(1, min(100, Int(child.attr("c") ?? "") ?? 1))
                appendText(String(repeating: " ", count: count), style: base, spans: &spans)
            case "tab":
                appendText("\t", style: base, spans: &spans)
            case "line-break":
                appendText("\n", style: base, spans: &spans)
            case "a":
                let href = (child.attr("href") ?? "").trimmed
                var next = base
                if let normalized = FormatText.normalizeURL(href) {
                    next.link = normalized
                } else if !href.isEmpty {
                    if href.hasPrefix("#") {
                        let target = String(href.dropFirst())
                        if footnotes.has(target) {
                            spans.append(footnotes.reference(target))
                            continue
                        }
                    }
                    diagnostics.add("link_unsupported", severity: .warning, message: "Ссылка с неподдерживаемой схемой оставлена текстом.", location: "odt")
                }
                collectInline(child.segments, style: next, spans: &spans, blocks: &blocks)
            case "note":
                if let id = child.attr("id"), !id.isEmpty, footnotes.has(id) {
                    spans.append(footnotes.reference(id))
                } else {
                    let body = child.firstDescendant("note-body")?.stringValue.trimmed ?? ""
                    if !body.isEmpty {
                        appendText(" [" + body + "]", style: base, spans: &spans)
                    }
                }
            case "frame", "image", "object", "drawing":
                if let block = handleFrame(child) {
                    blocks.append(block)
                }
            case "math":
                let linear = linearMath(child)
                if !linear.isEmpty {
                    diagnostics.add("formula_fallback", severity: .warning, message: "Формула ODT сохранена линейным текстом.", location: "odt")
                    blocks.append(.equation(text: linear, latex: nil))
                }
            case "bookmark", "bookmark-start", "bookmark-end", "soft-page-break", "change-start", "change-end":
                break
            case "ruby":
                collectInline(child.segments, style: base, spans: &spans, blocks: &blocks)
            default:
                collectInline(child.segments, style: base, spans: &spans, blocks: &blocks)
            }
        }
    }

    private func appendText(_ text: String, style: ODTInlineStyle, spans: inout [InlineSpan]) {
        let normalized = FormatText.decodeEntities(text)
        guard !normalized.isEmpty else { return }
        spans.append(InlineSpan(
            text: normalized,
            bold: style.info.bold ? true : nil,
            italic: style.info.italic ? true : nil,
            underline: style.info.underline ? true : nil,
            strike: style.info.strike ? true : nil,
            code: style.info.monospace ? true : nil,
            link: style.link,
            baseline: style.baseline
        ))
    }

    private func renderInline(_ segments: [FormatXMLSegment], style: ODTInlineStyle) -> [InlineSpan] {
        var spans: [InlineSpan] = []
        var blocks: [Block] = []
        collectInline(segments, style: style, spans: &spans, blocks: &blocks)
        return normalizeInline(spans)
    }

    private func trimOuterWhitespace(_ spans: [InlineSpan]) -> [InlineSpan] {
        var result = spans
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

    private func linearMath(_ node: FormatXMLNode) -> String {
        var pieces: [String] = []
        func walk(_ n: FormatXMLNode) {
            if n.name == "annotation" { return }
            for segment in n.segments {
                switch segment {
                case .text(let value):
                    let clean = FormatText.decodeEntities(value).trimmed
                    if !clean.isEmpty { pieces.append(clean) }
                case .element(let child):
                    walk(child)
                }
            }
        }
        walk(node)
        return FormatText.normalizeText(pieces.joined(separator: " ")).trimmed
    }

    private func handleFrame(_ node: FormatXMLNode) -> Block? {
        if node.name == "math" {
            let linear = linearMath(node)
            guard !linear.isEmpty else { return nil }
            diagnostics.add("formula_fallback", severity: .warning, message: "Формула ODT сохранена линейным текстом.", location: "odt")
            return .equation(text: linear, latex: nil)
        }
        if node.name == "image", let href = node.attr("href") {
            return images.resolve(href: href, alt: node.attr("name"))
        }
        if let image = node.firstDescendant("image") {
            let alt = node.attr("name") ?? node.firstDescendant("title")?.trimmedText
            return images.resolve(href: image.attr("href") ?? "", alt: alt)
        }
        if let math = node.firstDescendant("math") {
            let linear = linearMath(math)
            if !linear.isEmpty {
                diagnostics.add("formula_fallback", severity: .warning, message: "Формула ODT сохранена линейным текстом.", location: "odt")
                return .equation(text: linear, latex: nil)
            }
        }
        if let object = node.firstDescendant("object") ?? node.firstDescendant("drawing") {
            let alt = node.attr("name") ?? node.firstDescendant("title")?.trimmedText
            diagnostics.add("unsupported_object", severity: .warning, message: "Встроенный объект ODT заменён заглушкой.", location: "odt")
            return .unsupported(kind: object.name, altText: alt, diagnosticId: "unsupported_object")
        }
        return nil
    }

    private func walkList(_ node: FormatXMLNode, level: Int) {
        let clamped = min(6, max(0, level))
        if level > 6 {
            diagnostics.add("limit_exceeded", severity: .warning, message: "Вложенность списков ODT ограничена 6 уровнями.", location: "odt")
        }
        let isOrdered = isOrderedList(styleName: node.attr("style-name"))
        var listItems: [ListItem] = []

        func flushItems() {
            guard !listItems.isEmpty else { return }
            items.append(.block(.list(ListBlock(ordered: isOrdered, items: listItems))))
            listItems.removeAll()
        }

        for child in node.children {
            if child.name == "list-header" {
                let style = ODTInlineStyle(info: styles.resolveParagraph(child.attr("style-name")))
                let spans = trimOuterWhitespace(renderInline(child.segments, style: style))
                if !spans.plainText.trimmed.isEmpty {
                    listItems.append(ListItem(level: clamped, marker: isOrdered ? nil : bulletMarker(clamped), spans: spans))
                }
                continue
            }
            guard child.name == "list-item" else { continue }
            var itemSpans: [InlineSpan] = []
            var nestedLists: [FormatXMLNode] = []
            var otherBlocks: [FormatXMLNode] = []
            var paragraphs: [FormatXMLNode] = []
            for part in child.children {
                if part.name == "p" || part.name == "h" {
                    paragraphs.append(part)
                } else if part.name == "list" {
                    nestedLists.append(part)
                } else if ["table", "frame", "section", "image"].contains(part.name) {
                    otherBlocks.append(part)
                }
            }
            for (idx, p) in paragraphs.enumerated() {
                let style = ODTInlineStyle(info: styles.resolveParagraph(p.attr("style-name")))
                let pSpans = renderInline(p.segments, style: style)
                if idx > 0 && !itemSpans.isEmpty { itemSpans.append(InlineSpan(text: "\n")) }
                itemSpans.append(contentsOf: pSpans)
            }
            let finalItemSpans = trimOuterWhitespace(normalizeInline(itemSpans))
            if !finalItemSpans.plainText.trimmed.isEmpty {
                listItems.append(ListItem(level: clamped, marker: isOrdered ? nil : bulletMarker(clamped), spans: finalItemSpans))
            }
            for nested in nestedLists {
                flushItems()
                walkList(nested, level: level + 1)
            }
            for other in otherBlocks {
                flushItems()
                walkBlocks([other])
            }
        }
        flushItems()
    }

    private func bulletMarker(_ level: Int) -> String {
        switch level {
        case 0: return "•"
        case 1: return "◦"
        default: return "▪"
        }
    }

    private func isOrderedList(styleName: String?) -> Bool {
        guard let styleName else { return false }
        let lower = styleName.lowercased()
        if lower.contains("number") || lower.contains("ordered") || lower.contains("enum") || lower.contains("нумер") {
            return true
        }
        if lower.contains("bullet") || lower.contains("unordered") || lower.contains("марк") {
            return false
        }
        for style in contentRoot.descendants("list-style") where style.attr("name") == styleName {
            if style.firstDescendant("list-level-style-number") != nil { return true }
            if style.firstDescendant("list-level-style-bullet") != nil { return false }
        }
        return false
    }

    private func makeTable(_ node: FormatXMLNode) -> TableBlock? {
        var rows: [TableRow] = []
        var headerRow: TableRow?
        var columnCount = 0
        func processRows(_ parent: FormatXMLNode, isHeader: Bool) {
            for child in parent.children {
                if child.name == "table-header-rows" {
                    processRows(child, isHeader: true)
                } else if child.name == "table-row" {
                    var cells: [TableCell] = []
                    for cell in child.children {
                        if cell.name == "covered-table-cell" {
                            let span = max(1, min(1_000, Int(cell.attr("number-columns-spanned") ?? "") ?? 1))
                            cells.append(TableCell(spans: [], colSpan: span > 1 ? span : nil))
                            continue
                        }
                        guard cell.name == "table-cell" else { continue }
                        let colSpan = max(1, min(1_000, Int(cell.attr("number-columns-spanned") ?? "") ?? 1))
                        let rowSpan = max(1, min(1_000, Int(cell.attr("number-rows-spanned") ?? "") ?? 1))
                        let spans = cellTextSpans(cell)
                        cells.append(TableCell(spans: spans, colSpan: colSpan > 1 ? colSpan : nil, rowSpan: rowSpan > 1 ? rowSpan : nil))
                    }
                    guard !cells.isEmpty else { continue }
                    let width = cells.reduce(0) { $0 + ($1.colSpan ?? 1) }
                    columnCount = max(columnCount, width)
                    let row = TableRow(cells: cells)
                    if isHeader && headerRow == nil {
                        headerRow = row
                    } else {
                        rows.append(row)
                    }
                }
            }
        }
        processRows(node, isHeader: false)
        if rows.isEmpty && headerRow == nil { return nil }
        return TableBlock(header: headerRow, rows: rows, columnCount: max(1, columnCount))
    }

    private func cellTextSpans(_ cell: FormatXMLNode) -> [InlineSpan] {
        var spans: [InlineSpan] = []
        var paragraphCount = 0
        for child in cell.children {
            if child.name == "p" || child.name == "h" {
                if paragraphCount > 0 && !spans.isEmpty { spans.append(InlineSpan(text: "\n")) }
                let style = ODTInlineStyle(info: styles.resolveParagraph(child.attr("style-name")))
                var innerBlocks: [Block] = []
                collectInline(child.segments, style: style, spans: &spans, blocks: &innerBlocks)
                if !innerBlocks.isEmpty {
                    diagnostics.add("odt_nested_table_flattened", severity: .warning, message: "Вложенное содержимое ячейки ODT упрощено до текста.", location: "odt")
                }
                paragraphCount += 1
            } else if child.name == "table" {
                diagnostics.add("odt_nested_table_flattened", severity: .warning, message: "Вложенная таблица ODT упрощена до текста.", location: "odt")
            } else if child.name == "list" {
                diagnostics.add("odt_nested_table_flattened", severity: .warning, message: "Список в ячейке ODT упрощён до текста.", location: "odt")
                var innerBlocks: [Block] = []
                collectInline(child.segments, style: ODTInlineStyle(), spans: &spans, blocks: &innerBlocks)
            }
        }
        return normalizeInline(spans)
    }
}
