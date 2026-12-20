import XCTest
import EZSheetCore
@testable import DocxKit

final class GoldenDocxTests: XCTestCase {
    private func goldenURL() -> URL? {
        if let path = ProcessInfo.processInfo.environment["EZSHEET_GOLDEN_DOCX"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    func testGoldenExamDocument() async throws {
        guard let url = goldenURL() else {
            throw XCTSkip("Целевой DOCX не найден; задайте EZSHEET_GOLDEN_DOCX")
        }
        let parser = DocxParser()
        let result = try await parser.parse(url: url)
        let doc = result.document
        let stats = result.stats
        print("GOLDEN title=\(doc.title)")
        print("GOLDEN subtitle=\(doc.subtitle ?? "nil")")
        print("GOLDEN topics=\(doc.topics.count) sections=\(stats.sectionCount) subsections=\(stats.subsectionCount) tables=\(stats.tableCount) rows=\(stats.tableRowCount) cells=\(stats.tableCellCount) emptyCells=\(stats.emptyTableCellCount) code=\(stats.codeBlockCount) list=\(stats.listItemCount) bullets=\(stats.listBulletCount) circles=\(stats.listCircleCount) inline=\(stats.inlineCodeRunCount) inlineParas=\(stats.inlineCodeParagraphCount) inlineTableCells=\(stats.inlineCodeTableCellCount) backticks=\(stats.backtickCount) pageBreaks=\(stats.pageBreakCount) toc=\(stats.tocEntryCount) paragraphs=\(stats.paragraphCount) front=\(doc.frontMatter.count) diags=\(doc.diagnostics.count)")

        XCTAssertEqual(doc.title, "Ответы к экзамену")
        XCTAssertEqual(doc.subtitle, "Курс «Базовое программирование на C/C++» · осенний семестр 2026")
        XCTAssertEqual(doc.topics.count, 18)
        XCTAssertEqual(stats.tocEntryCount, 18)
        XCTAssertEqual(stats.sectionCount, 108)
        XCTAssertEqual(stats.subsectionCount, 95)
        XCTAssertEqual(stats.tableCount, 42)
        XCTAssertEqual(stats.tableRowCount, 262)
        XCTAssertEqual(stats.tableCellCount, 840)
        XCTAssertEqual(stats.codeBlockCount, 73)
        XCTAssertEqual(stats.listItemCount, 749)
        XCTAssertEqual(stats.listBulletCount, 711)
        XCTAssertEqual(stats.listCircleCount, 38)
        XCTAssertEqual(stats.inlineCodeRunCount, 1813)
        XCTAssertEqual(stats.inlineCodeParagraphCount, 566)
        XCTAssertEqual(stats.inlineCodeTableCellCount, 275)
        XCTAssertEqual(stats.emptyTableCellCount, 1)
        // В исходном word/document.xml 502 literal-backtick: 458 вне таблиц + 44 в ячейках таблиц.
        XCTAssertEqual(stats.backtickCount, 502)
        XCTAssertEqual(stats.pageBreakCount, 19)
        XCTAssertEqual(stats.warningCount, 0)
        XCTAssertEqual(stats.errorCount, 0)
        XCTAssertEqual(doc.assets.count, 0)
        XCTAssertEqual(doc.footnotes.count, 0)

        for (index, topic) in doc.topics.enumerated() {
            XCTAssertEqual(topic.ordinal, index + 1)
            XCTAssertEqual(topic.sections.count, 6, "topic \(index + 1)")
            XCTAssertNotNil(topic.metadata)
            XCTAssertFalse(topic.sections.contains { $0.title == "Оглавление" })
        }
        XCTAssertEqual(doc.topics.first?.title, "Вопрос 01. История C/C++. Парадигмы ООП")
        XCTAssertTrue(doc.topics[5].sections.flatMap { $0.allBlocks() }.contains { block in
            if case .code = block { return true }
            return false
        })
        // Literal backticks and the ** header cell must survive.
        XCTAssertTrue(doc.fullText.contains("`"))
        let allTables = doc.topics.flatMap { $0.sections.flatMap { $0.allBlocks() } }.compactMap { block -> TableBlock? in
            if case .table(let t) = block { return t }
            return nil
        }
        XCTAssertEqual(allTables.count, 42)
        XCTAssertTrue(allTables.contains { table in
            (table.header?.cells.contains { $0.plainText.trimmed == "**" } ?? false)
        })
        // Target document has no merged cells.
        XCTAssertFalse(allTables.contains { table in
            let rows = (table.header.map { [$0] } ?? []) + table.rows
            return rows.contains { row in
                row.cells.contains { ($0.colSpan ?? 1) != 1 || ($0.rowSpan ?? 1) != 1 }
            }
        })
        // List markers are not duplicated in item text.
        let allLists = doc.topics.flatMap { $0.sections.flatMap { $0.allBlocks() } }.compactMap { block -> ListBlock? in
            if case .list(let l) = block { return l }
            return nil
        }
        for list in allLists {
            for item in list.items {
                let text = item.spans.plainText
                XCTAssertFalse(text.hasPrefix("• ") || text.hasPrefix("◦ "), "Маркер остался в тексте: \(text.prefix(30))")
            }
        }
        // All code blocks are inside sections and non-empty.
        let codeBlocks = doc.topics.flatMap { $0.sections.flatMap { $0.allBlocks() } }.compactMap { block -> String? in
            if case .code(let text, _) = block { return text }
            return nil
        }
        XCTAssertEqual(codeBlocks.count, 73)
        XCTAssertTrue(codeBlocks.allSatisfy { !$0.isEmpty })
        XCTAssertTrue(codeBlocks.contains { $0.contains("\n") })
        XCTAssertFalse(doc.fullText.isEmpty)
        XCTAssertEqual(result.sourceSHA256.count, 64)
    }
}
