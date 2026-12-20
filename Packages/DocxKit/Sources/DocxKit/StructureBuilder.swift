import Foundation
import EZSheetCore

struct StructureResult {
    var title: String
    var subtitle: String?
    var frontMatter: [Block]
    var topics: [Topic]
    var tocEntryCount: Int
}

enum StructureBuilder {
    private static let topicRegex = try! NSRegularExpression(
        pattern: #"^(Вопрос|Билет|Тема|Question)\s*№?\s*(\d+)"#,
        options: [.caseInsensitive]
    )

    static func build(items: [BodyItem], fallbackTitle: String, diagnostics: DiagnosticBag, h1AsTopics: Bool = true) -> StructureResult {
        if !h1AsTopics {
            return buildSingleTopic(items: items, fallbackTitle: fallbackTitle, diagnostics: diagnostics)
        }
        let tocIndex = items.firstIndex { item in
            if case .heading(let level, let text) = item.kind, level == 1 {
                let normalized = text.trimmed.lowercased()
                return normalized == "оглавление" || normalized == "содержание" || normalized == "contents"
            }
            return false
        }

        let examTopicIndices: [Int] = items.indices.filter { index in
            guard case .heading(let level, let text) = items[index].kind, level == 1 else { return false }
            return topicNumber(in: text) != nil
        }

        let topicIndices: [Int]
        if !examTopicIndices.isEmpty {
            topicIndices = examTopicIndices
        } else {
            topicIndices = items.indices.filter { index in
                if let tocIndex = tocIndex, index <= tocIndex { return false }
                if case .heading(let level, _) = items[index].kind {
                    return level == 1 && index != tocIndex
                }
                return false
            }
        }

        let effectiveTopicIndices: [Int]
        if topicIndices.isEmpty {
            effectiveTopicIndices = []
        } else {
            effectiveTopicIndices = topicIndices
        }

        let firstTopicIndex = effectiveTopicIndices.first
        let frontCut = tocIndex ?? firstTopicIndex ?? items.count
        let tocEntryCount: Int
        if let tocIndex = tocIndex, let firstTopicIndex = firstTopicIndex, tocIndex < firstTopicIndex {
            tocEntryCount = items[(tocIndex + 1)..<firstTopicIndex].filter { item in
                if case .heading = item.kind { return false }
                if case .block(.paragraph(let spans)) = item.kind {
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
        if effectiveTopicIndices.isEmpty {
            let contentStart = tocIndex.map { $0 + 1 } ?? 0
            let content = Array(items[min(contentStart, items.count)...])
            let title = fallbackTitle.trimmed.isEmpty ? "Документ" : fallbackTitle
            if !content.isEmpty {
                topics.append(buildTopic(
                    title: title,
                    ordinal: 1,
                    items: content,
                    id: "t01",
                    diagnostics: diagnostics
                ))
            }
        } else {
            for (position, start) in effectiveTopicIndices.enumerated() {
                let end = position + 1 < effectiveTopicIndices.count ? effectiveTopicIndices[position + 1] : items.count
                guard start < end, case .heading(_, let rawTitle) = items[start].kind else { continue }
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

        return StructureResult(
            title: front.title,
            subtitle: front.subtitle,
            frontMatter: front.frontMatter,
            topics: topics,
            tocEntryCount: tocEntryCount
        )
    }


    private static func buildSingleTopic(items: [BodyItem], fallbackTitle: String, diagnostics: DiagnosticBag) -> StructureResult {
        let tocIndex = items.firstIndex { item in
            if case .heading(let level, let text) = item.kind, level == 1 {
                let normalized = text.trimmed.lowercased()
                return normalized == "оглавление" || normalized == "содержание" || normalized == "contents"
            }
            return false
        }
        let searchStart = tocIndex.map { $0 + 1 } ?? 0
        let firstH1 = items.indices.first { index in
            guard index >= searchStart, case .heading(let level, _) = items[index].kind else { return false }
            return level == 1
        }
        let frontCut = tocIndex ?? firstH1 ?? items.count
        let front = extractFrontMatter(Array(items[0..<min(frontCut, items.count)]), fallbackTitle: fallbackTitle)
        var tocEntryCount = 0
        if let tocIndex, let firstH1, tocIndex < firstH1 {
            tocEntryCount = items[(tocIndex + 1)..<firstH1].filter { item in
                if case .block(.paragraph(let spans)) = item.kind {
                    return !spans.plainText.trimmed.isEmpty
                }
                return false
            }.count
        }
        let contentStart = firstH1 ?? (tocIndex.map { $0 + 1 } ?? 0)
        var content: [BodyItem] = []
        if contentStart < items.count {
            for item in items[contentStart...] {
                var copy = item
                if case .heading(let level, let text) = item.kind {
                    copy.kind = .heading(level: min(3, level + 1), text: text)
                }
                content.append(copy)
            }
        }
        var topics: [Topic] = []
        if !content.isEmpty {
            let title = front.title.trimmed.isEmpty ? (fallbackTitle.trimmed.isEmpty ? "Документ" : fallbackTitle) : front.title
            topics.append(buildTopic(title: title, ordinal: 1, items: content, id: "t01", diagnostics: diagnostics))
        }
        return StructureResult(title: front.title, subtitle: front.subtitle, frontMatter: front.frontMatter, topics: topics, tocEntryCount: tocEntryCount)
    }

    private static func topicNumber(in text: String) -> Int? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = topicRegex.firstMatch(in: text, options: [], range: range), match.numberOfRanges > 2 else { return nil }
        return Int(ns.substring(with: match.range(at: 2)))
    }

    private static func itemText(_ item: BodyItem) -> String {
        switch item.kind {
        case .heading(_, let text): return text
        case .block(let block):
            if case .paragraph(let spans) = block { return spans.plainText.trimmed }
            return block.plainText.trimmed
        case .listItem(let item, _): return item.spans.plainText.trimmed
        }
    }

    private static func extractFrontMatter(_ items: [BodyItem], fallbackTitle: String) -> (title: String, subtitle: String?, frontMatter: [Block]) {
        guard !items.isEmpty else {
            return (fallbackTitle.trimmed.isEmpty ? "Документ" : fallbackTitle, nil, [])
        }
        var titleIndex: Int?
        var bestSize: Double = 0
        for (index, item) in items.enumerated() {
            guard case .block(.paragraph(let spans)) = item.kind, !spans.plainText.trimmed.isEmpty else { continue }
            if item.maxFontSize > bestSize {
                bestSize = item.maxFontSize
                titleIndex = index
            }
        }
        if titleIndex == nil {
            titleIndex = items.firstIndex { item in
                if case .heading(let level, _) = item.kind, level == 1 { return true }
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
                if case .block(.paragraph(let spans)) = items[idx].kind {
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
            switch item.kind {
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

    private static func buildTopic(
        title: String,
        ordinal: Int,
        items: [BodyItem],
        id: String,
        diagnostics: DiagnosticBag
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
            switch item.kind {
            case .heading(let level, let text):
                flushList()
                seenSection = true
                let clean = text.trimmed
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

enum StatsCalculator {
    static func compute(
        topics: [Topic],
        frontMatter: [Block],
        inlineCodeRunCount: Int,
        tocEntryCount: Int,
        pageBreakCount: Int,
        diagnostics: [Diagnostic]
    ) -> ParseStats {
        var stats = ParseStats()
        stats.topicCount = topics.count
        stats.inlineCodeRunCount = inlineCodeRunCount
        stats.tocEntryCount = tocEntryCount
        stats.pageBreakCount = pageBreakCount
        stats.warningCount = diagnostics.filter { $0.severity == .warning }.count
        stats.errorCount = diagnostics.filter { $0.severity == .error }.count

        func countBackticks(_ text: String) {
            stats.backtickCount += text.reduce(0) { $0 + ($1 == "`" ? 1 : 0) }
        }

        func countSpans(_ spans: [InlineSpan]) {
            for span in spans { countBackticks(span.text) }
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
