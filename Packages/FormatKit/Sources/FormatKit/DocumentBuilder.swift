import Foundation
import EZSheetCore

enum ContentItem {
    case heading(level: Int, text: String)
    case block(Block)
    case listItem(ListItem, ordered: Bool)

    var plainText: String {
        switch self {
        case .heading(_, let text): return text
        case .block(let block): return block.plainText
        case .listItem(let item, _): return item.spans.plainText
        }
    }
}

struct FormatStructureResult {
    var title: String
    var subtitle: String?
    var frontMatter: [Block]
    var topics: [Topic]
    var tocEntryCount: Int
}

enum FormatStructureBuilder {
    private static let topicRegex = try! NSRegularExpression(
        pattern: #"^(Вопрос|Билет|Тема|Question|Глава|Раздел)\s*№?\s*(\d+)"#,
        options: [.caseInsensitive]
    )

    static func build(
        items: [ContentItem],
        fallbackTitle: String,
        diagnostics: FormatDiagnosticBag,
        h1AsTopics: Bool = true
    ) -> FormatStructureResult {
        if !h1AsTopics {
            return buildSingleTopic(items: items, fallbackTitle: fallbackTitle, diagnostics: diagnostics)
        }
        let tocIndex = items.firstIndex { item in
            if case .heading(let level, let text) = item, level == 1 {
                let normalized = text.trimmed.lowercased()
                return normalized == "оглавление" || normalized == "содержание" || normalized == "contents"
            }
            return false
        }
        let examTopicIndices: [Int] = items.indices.filter { index in
            guard case .heading(let level, let text) = items[index], level == 1 else { return false }
            return topicNumber(in: text) != nil
        }
        let topicIndices: [Int]
        if !examTopicIndices.isEmpty {
            topicIndices = examTopicIndices
        } else {
            topicIndices = items.indices.filter { index in
                if let tocIndex, index <= tocIndex { return false }
                if case .heading(let level, _) = items[index] { return level == 1 && index != tocIndex }
                return false
            }
        }
        let firstTopicIndex = topicIndices.first
        let frontCut = tocIndex ?? firstTopicIndex ?? 0
        let tocEntryCount: Int
        if let tocIndex, let firstTopicIndex, tocIndex < firstTopicIndex {
            tocEntryCount = items[(tocIndex + 1)..<firstTopicIndex].filter { item in
                if case .heading = item { return false }
                if case .block(.paragraph(let spans)) = item {
                    return !spans.plainText.trimmed.isEmpty
                }
                return false
            }.count
        } else {
            tocEntryCount = 0
        }
        let frontItems = Array(items[0..<min(frontCut, items.count)])
        let front = extractFrontMatter(frontItems, fallbackTitle: fallbackTitle)
        var topics: [Topic] = []
        if topicIndices.isEmpty {
            let contentStart = tocIndex.map { $0 + 1 } ?? 0
            let content = Array(items[min(contentStart, items.count)...])
            let title = fallbackTitle.trimmed.isEmpty ? "Документ" : fallbackTitle
            if !content.isEmpty {
                topics.append(buildTopic(title: title, ordinal: 1, items: content, id: "t01", diagnostics: diagnostics))
            }
        } else {
            for (position, start) in topicIndices.enumerated() {
                let end = position + 1 < topicIndices.count ? topicIndices[position + 1] : items.count
                guard start < end, case .heading(_, let rawTitle) = items[start] else { continue }
                let title = rawTitle.trimmed
                let ordinal = topicNumber(in: title) ?? (position + 1)
                let slice = Array(items[(start + 1)..<end])
                let topic = buildTopic(
                    title: title,
                    ordinal: ordinal,
                    items: slice,
                    id: String(format: "t%02d", position + 1),
                    diagnostics: diagnostics
                )
                topics.append(topic)
            }
        }
        return FormatStructureResult(
            title: front.title,
            subtitle: front.subtitle,
            frontMatter: front.frontMatter,
            topics: topics,
            tocEntryCount: tocEntryCount
        )
    }

    private static func buildSingleTopic(items: [ContentItem], fallbackTitle: String, diagnostics: FormatDiagnosticBag) -> FormatStructureResult {
        let tocIndex = items.firstIndex { item in
            if case .heading(let level, let text) = item, level == 1 {
                let normalized = text.trimmed.lowercased()
                return normalized == "оглавление" || normalized == "содержание" || normalized == "contents"
            }
            return false
        }
        let searchStart = tocIndex.map { $0 + 1 } ?? 0
        let firstH1 = items.indices.first { index in
            guard index >= searchStart, case .heading(let level, _) = items[index] else { return false }
            return level == 1
        }
        let frontCut = tocIndex ?? firstH1 ?? 0
        let front = extractFrontMatter(Array(items[0..<min(frontCut, items.count)]), fallbackTitle: fallbackTitle)
        var tocEntryCount = 0
        if let tocIndex, let firstH1, tocIndex < firstH1 {
            tocEntryCount = items[(tocIndex + 1)..<firstH1].filter { item in
                if case .block(.paragraph(let spans)) = item { return !spans.plainText.trimmed.isEmpty }
                return false
            }.count
        }
        let contentStart = firstH1 ?? (tocIndex.map { $0 + 1 } ?? 0)
        var content: [ContentItem] = []
        if contentStart < items.count {
            for item in items[contentStart...] {
                var copy = item
                if case .heading(let level, let text) = item {
                    copy = .heading(level: min(3, level + 1), text: text)
                }
                content.append(copy)
            }
        }
        var topics: [Topic] = []
        if !content.isEmpty {
            let title = front.title.trimmed.isEmpty ? (fallbackTitle.trimmed.isEmpty ? "Документ" : fallbackTitle) : front.title
            topics.append(buildTopic(title: title, ordinal: 1, items: content, id: "t01", diagnostics: diagnostics))
        }
        return FormatStructureResult(title: front.title, subtitle: front.subtitle, frontMatter: front.frontMatter, topics: topics, tocEntryCount: tocEntryCount)
    }

    private static func topicNumber(in text: String) -> Int? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = topicRegex.firstMatch(in: text, options: [], range: range), match.numberOfRanges > 2 else { return nil }
        return Int(ns.substring(with: match.range(at: 2)))
    }

    private static func itemText(_ item: ContentItem) -> String {
        switch item {
        case .heading(_, let text): return text
        case .block(let block):
            if case .paragraph(let spans) = block { return spans.plainText.trimmed }
            return block.plainText.trimmed
        case .listItem(let listItem, _): return listItem.spans.plainText.trimmed
        }
    }

    private static func extractFrontMatter(_ items: [ContentItem], fallbackTitle: String) -> (title: String, subtitle: String?, frontMatter: [Block]) {
        guard !items.isEmpty else {
            return (fallbackTitle.trimmed.isEmpty ? "Документ" : fallbackTitle, nil, [])
        }
        var titleIndex: Int?
        var bestSize: Double = 0
        for (index, item) in items.enumerated() {
            guard case .block(.paragraph(let spans)) = item, !spans.plainText.trimmed.isEmpty else { continue }
            let size = itemMaxFontSize(item)
            if size > bestSize {
                bestSize = size
                titleIndex = index
            }
        }
        if titleIndex == nil {
            titleIndex = items.firstIndex { item in
                if case .heading(let level, _) = item, level == 1 { return true }
                return !itemText(item).isEmpty
            }
        }
        guard let titleIdx = titleIndex else {
            return (fallbackTitle.trimmed.isEmpty ? "Документ" : fallbackTitle, nil, [])
        }
        var title = itemText(items[titleIdx])
        if title.isEmpty { title = fallbackTitle.trimmed.isEmpty ? "Документ" : fallbackTitle }
        var subtitleIndex: Int?
        var subtitle: String?
        if titleIdx + 1 < items.count {
            for idx in (titleIdx + 1)..<items.count {
                if case .block(.paragraph(let spans)) = items[idx] {
                    let text = spans.plainText.trimmed
                    if !text.isEmpty {
                        subtitleIndex = idx
                        subtitle = text
                        break
                    }
                }
            }
        }
        var frontMatter: [Block] = []
        for (index, item) in items.enumerated() where index != titleIdx && index != subtitleIndex {
            switch item {
            case .heading(_, let text):
                let trimmed = text.trimmed
                if !trimmed.isEmpty {
                    frontMatter.append(.paragraph([InlineSpan(text: trimmed, bold: true)]))
                }
            case .block(let block):
                if case .paragraph(let spans) = block {
                    if !spans.plainText.trimmed.isEmpty { frontMatter.append(.paragraph(spans)) }
                } else {
                    frontMatter.append(block)
                }
            case .listItem(let listItem, _):
                if !listItem.spans.plainText.trimmed.isEmpty {
                    frontMatter.append(.paragraph(listItem.spans))
                }
            }
        }
        return (title, subtitle, frontMatter)
    }

    private static func itemMaxFontSize(_ item: ContentItem) -> Double {
        // Formatters carry no font sizes; prefer the first meaningful paragraph as title.
        if case .block(.paragraph(let spans)) = item {
            let text = spans.plainText.trimmed
            if text.count <= 120 { return 1 }
        }
        return 0
    }

    private static func buildTopic(
        title: String,
        ordinal: Int,
        items: [ContentItem],
        id: String,
        diagnostics: FormatDiagnosticBag
    ) -> Topic {
        var sections: [SectionNode] = []
        var currentH2: Int?
        var currentH3: Int?
        var currentList: ListBlock?
        var metadata: String?
        var seenSection = false

        func flushList() {
            guard let list = currentList else { return }
            currentList = nil
            appendDirect(.list(list))
        }

        func appendDirect(_ block: Block) {
            if let h2 = currentH2, let h3 = currentH3, h2 < sections.count, h3 < sections[h2].children.count {
                sections[h2].children[h3].blocks.append(block)
            } else if let h2 = currentH2, h2 < sections.count {
                sections[h2].blocks.append(block)
            } else {
                ensureImplicitSection()
                if let h2 = currentH2 {
                    sections[h2].blocks.append(block)
                }
            }
        }

        func ensureImplicitSection() {
            if currentH2 == nil {
                let sectionId = "\(id)-s\(sections.count + 1)"
                sections.append(SectionNode(id: sectionId, level: 2, title: "", blocks: [], children: []))
                currentH2 = sections.count - 1
                currentH3 = nil
            }
        }

        func appendBlock(_ block: Block) {
            flushList()
            appendDirect(block)
        }

        func appendListItem(_ item: ListItem, ordered: Bool) {
            if var list = currentList, list.ordered == ordered {
                list.items.append(item)
                currentList = list
            } else {
                flushList()
                currentList = ListBlock(ordered: ordered, items: [item])
            }
        }

        for item in items {
            switch item {
            case .heading(let level, let text):
                flushList()
                seenSection = true
                let clean = text.trimmed
                if clean.isEmpty { continue }
                if level <= 2 {
                    let sectionId = "\(id)-s\(sections.count + 1)"
                    sections.append(SectionNode(id: sectionId, level: 2, title: clean, blocks: [], children: []))
                    currentH2 = sections.count - 1
                    currentH3 = nil
                } else {
                    ensureImplicitSection()
                    guard let h2 = currentH2 else { continue }
                    let childId = "\(sections[h2].id)-c\(sections[h2].children.count + 1)"
                    sections[h2].children.append(SectionNode(id: childId, level: 3, title: clean, blocks: [], children: []))
                    currentH3 = sections[h2].children.count - 1
                }
            case .block(let block):
                if !seenSection, case .paragraph(let spans) = block {
                    let text = spans.plainText.trimmed
                    if metadata == nil && (text.hasPrefix("Лекции:") || text.hasPrefix("Источники:")) {
                        metadata = text
                        continue
                    }
                }
                appendBlock(block)
            case .listItem(let listItem, let ordered):
                appendListItem(listItem, ordered: ordered)
            }
        }
        flushList()
        if sections.isEmpty && metadata == nil {
            diagnostics.add("empty_topic_title", severity: .info, message: "Вопрос «\(title)» не содержит разделов.", location: id)
        }
        return Topic(id: id, ordinal: ordinal, title: title, metadata: metadata, sections: sections, isManual: false)
    }
}

enum FormatStatsCalculator {
    static func compute(
        topics: [Topic],
        frontMatter: [Block],
        tocEntryCount: Int,
        diagnostics: [Diagnostic]
    ) -> ParseStats {
        var stats = ParseStats()
        stats.topicCount = topics.count
        stats.tocEntryCount = tocEntryCount
        stats.warningCount = diagnostics.filter { $0.severity == .warning }.count
        stats.errorCount = diagnostics.filter { $0.severity == .error }.count

        func countBackticks(_ text: String) {
            stats.backtickCount += text.reduce(0) { $0 + ($1 == "`" ? 1 : 0) }
        }

        func countSpans(_ spans: [InlineSpan]) {
            for span in spans {
                countBackticks(span.text)
                if span.code == true { stats.inlineCodeRunCount += 1 }
            }
        }

        func countCell(_ cell: TableCell) {
            countSpans(cell.spans)
            if cell.plainText.isEmpty { stats.emptyTableCellCount += 1 }
            if cell.spans.containsCode { stats.inlineCodeTableCellCount += 1 }
        }

        func visit(blocks: [Block]) {
            for block in blocks {
                switch block {
                case .paragraph(let spans):
                    stats.paragraphCount += 1
                    if spans.containsCode { stats.inlineCodeParagraphCount += 1 }
                    countSpans(spans)
                case .list(let list):
                    stats.listItemCount += list.items.count
                    for item in list.items {
                        if item.marker == "•" { stats.listBulletCount += 1 }
                        if item.marker == "◦" { stats.listCircleCount += 1 }
                        if item.spans.containsCode { stats.inlineCodeParagraphCount += 1 }
                        countSpans(item.spans)
                    }
                case .code(let text, _):
                    stats.codeBlockCount += 1
                    countBackticks(text)
                case .table(let table):
                    stats.tableCount += 1
                    var rows = table.rows
                    var cells = table.rows.reduce(0) { $0 + $1.cells.count }
                    for row in table.rows { row.cells.forEach(countCell) }
                    if let header = table.header {
                        stats.tableRowCount += 1
                        cells += header.cells.count
                        header.cells.forEach(countCell)
                        rows.insert(header, at: 0)
                    }
                    stats.tableRowCount += rows.count - (table.header == nil ? 0 : 1)
                    stats.tableCellCount += cells
                case .image:
                    stats.imageCount += 1
                case .equation(let text, _, _):
                    countBackticks(text)
                case .unsupported:
                    break
                }
            }
        }

        visit(blocks: frontMatter)
        func visitSection(_ section: SectionNode) {
            if section.level <= 2 { stats.sectionCount += 1 } else { stats.subsectionCount += 1 }
            countBackticks(section.title)
            visit(blocks: section.blocks)
            for child in section.children { visitSection(child) }
        }
        for topic in topics {
            countBackticks(topic.title)
            countBackticks(topic.metadata ?? "")
            for section in topic.sections { visitSection(section) }
        }
        return stats
    }
}

struct FinalizedImport {
    let result: ParseResult
}

func finalizeImport(
    format: ImportFormat,
    parserVersion: String,
    items: [ContentItem],
    fallbackTitle: String,
    explicitTitle: String? = nil,
    explicitSubtitle: String? = nil,
    frontMatterOverride: [Block]? = nil,
    footnotes: [Footnote] = [],
    assets: FormatAssetStore,
    diagnostics: FormatDiagnosticBag,
    sourceHash: String,
    h1AsTopics: Bool
) -> ParseResult {
    var structure = FormatStructureBuilder.build(
        items: items,
        fallbackTitle: explicitTitle?.trimmed.isEmpty == false ? explicitTitle!.trimmed : fallbackTitle,
        diagnostics: diagnostics,
        h1AsTopics: h1AsTopics
    )
    if let explicitTitle, !explicitTitle.trimmed.isEmpty {
        structure.title = explicitTitle.trimmed
    }
    if let explicitSubtitle, !explicitSubtitle.trimmed.isEmpty {
        structure.subtitle = explicitSubtitle.trimmed
    }
    if let frontMatterOverride {
        structure.frontMatter = frontMatterOverride
    }
    let finalDiagnostics = diagnostics.items
    let document = NormalizedDocument(
        schemaVersion: ParserInfo.schemaVersion,
        title: structure.title,
        subtitle: structure.subtitle,
        frontMatter: structure.frontMatter,
        topics: structure.topics,
        assets: assets.sortedAssets,
        diagnostics: finalDiagnostics,
        footnotes: footnotes
    )
    let stats = FormatStatsCalculator.compute(
        topics: structure.topics,
        frontMatter: structure.frontMatter,
        tocEntryCount: structure.tocEntryCount,
        diagnostics: finalDiagnostics
    )
    return ParseResult(
        document: document,
        diagnostics: finalDiagnostics,
        stats: stats,
        sourceSHA256: sourceHash,
        assetData: assets.assetData,
        parserVersion: parserVersion,
        format: format.rawValue
    )
}

func checkCharacterAndBlockLimits(text: String, items: [ContentItem], options: DocumentImportOptions) throws {
    if text.count > options.maxCharacters {
        throw ParserError.limitExceeded("число символов (\(options.maxCharacters))")
    }
    if items.count > options.maxBlocks {
        throw ParserError.limitExceeded("число блоков (\(options.maxBlocks))")
    }
}

func normalizeInline(_ spans: [InlineSpan]) -> [InlineSpan] {
    spans.map { span in
        var copy = span
        copy.text = copy.text.precomposedStringWithCanonicalMapping
        return copy
    }.merged()
}
