import XCTest
import Foundation
import CoreGraphics
import ImageIO
import ZIPFoundation
import EZSheetCore
@testable import DocxKit

final class SyntheticDocxTests: XCTestCase {
    // MARK: - DOCX builder

    private func makeDocx(
        files: [String: Data],
        extension ext: String = "docx",
        documentPath: String = "word/document.xml",
        documentXML: String? = nil,
        contentTypes: String? = nil,
        rootRels: String? = nil
    ) throws -> URL {
        var all = files
        if let documentXML {
            all[documentPath] = Data(documentXML.utf8)
        }
        if let contentTypes {
            all["[Content_Types].xml"] = Data(contentTypes.utf8)
        } else if all["[Content_Types].xml"] == nil {
            all["[Content_Types].xml"] = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
              <Override PartName="/\(documentPath)" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
            </Types>
            """.utf8)
        }
        if let rootRels {
            all["_rels/.rels"] = Data(rootRels.utf8)
        } else if all["_rels/.rels"] == nil {
            all["_rels/.rels"] = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="\(documentPath)"/>
            </Relationships>
            """.utf8)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ezsheet-synthetic-\(UUID().uuidString).\(ext)")
        let archive = try Archive(url: url, accessMode: .create)
        for path in all.keys.sorted() {
            let data = all[path]!
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: .deflate,
                provider: { position, size in
                    data.subdata(in: Int(position)..<(Int(position) + size))
                }
            )
        }
        return url
    }

    private func wrapDocument(_ body: String, extraNamespaces: String = "") -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
                    xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
                    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
                    xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"
                    xmlns:v="urn:schemas-microsoft-com:vml"
                    \(extraNamespaces)>
          <w:body>\(body)</w:body>
        </w:document>
        """
    }

    private func parse(_ url: URL, options: ParseOptions = .default) async throws -> ParseResult {
        defer { try? FileManager.default.removeItem(at: url) }
        return try await DocxParser().parse(url: url, options: options)
    }

    // MARK: - Feature test

    func testFormattingListsTablesCodeControlsRevisionsAlternateContent() async throws {
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="Normal" w:default="1"><w:name w:val="Normal"/></w:style>
          <w:style w:type="paragraph" w:styleId="H1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="H2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="H3"><w:name w:val="heading 3"/><w:basedOn w:val="H2"/><w:pPr><w:outlineLvl w:val="2"/></w:pPr></w:style>
          <w:style w:type="character" w:styleId="CodeChar"><w:name w:val="CodeChar"/><w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo"/></w:rPr></w:style>
        </w:styles>
        """
        let numbering = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:abstractNum w:abstractNumId="1">
            <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl>
            <w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%2)"/></w:lvl>
          </w:abstractNum>
          <w:num w:numId="5"><w:abstractNumId w:val="1"/></w:num>
        </w:numbering>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
          <Relationship Id="rIdNum" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>
          <Relationship Id="rIdLink" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.org/learn" TargetMode="External"/>
          <Relationship Id="rIdBad" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="javascript:alert(1)" TargetMode="External"/>
          <Relationship Id="rIdFoot" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/>
        </Relationships>
        """
        let footnotes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:footnote w:id="3"><w:p><w:r><w:t>Текст сноски</w:t></w:r></w:p></w:footnote>
        </w:footnotes>
        """
        let body = """
        <w:p><w:r><w:rPr><w:sz w:val="40"/></w:rPr><w:t>Мой конспект</w:t></w:r></w:p>
        <w:p><w:r><w:t>Курс C++</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="H1"/></w:pPr><w:r><w:t>Оглавление</w:t></w:r></w:p>
        <w:p><w:r><w:t>Вопрос 01. Указатели</w:t></w:r></w:p>
        <w:p><w:r><w:t>Вопрос 02. Ссылки</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="H1"/></w:pPr><w:r><w:t>Вопрос 01. Указатели</w:t></w:r></w:p>
        <w:p><w:r><w:t>Лекции: 01</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="H2"/></w:pPr><w:r><w:t>Краткий ответ</w:t></w:r></w:p>
        <w:p>
          <w:r><w:t xml:space="preserve">Код </w:t></w:r>
          <w:r><w:rPr><w:rFonts w:ascii="DejaVu Sans Mono"/><w:b/></w:rPr><w:t>std::vector</w:t></w:r>
          <w:r><w:t> и literal `backtick`</w:t></w:r>
        </w:p>
        <w:p><w:r><w:t>• Первый пункт с </w:t></w:r><w:r><w:rPr><w:rStyle w:val="CodeChar"/></w:rPr><w:t>int*</w:t></w:r></w:p>
        <w:p><w:r><w:t>◦ Вложенный пункт</w:t></w:r></w:p>
        <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="5"/></w:numPr></w:pPr><w:r><w:t>Нумерованный</w:t></w:r></w:p>
        <w:p><w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="5"/></w:numPr></w:pPr><w:r><w:t>Вложенный нумерованный</w:t></w:r></w:p>
        <w:p><w:pPr><w:ind w:left="400"/></w:pPr>
          <w:r><w:rPr><w:rFonts w:ascii="DejaVu Sans Mono"/></w:rPr><w:t xml:space="preserve">int main() {</w:t><w:br/><w:t xml:space="preserve">    return 0;</w:t><w:br/><w:br/><w:t>}</w:t></w:r>
        </w:p>
        <w:p><w:pPr><w:pStyle w:val="H2"/></w:pPr><w:r><w:t>Таблица</w:t></w:r></w:p>
        <w:tbl>
          <w:tblPr><w:tblLook w:firstRow="1"/></w:tblPr>
          <w:tblGrid><w:gridCol/><w:gridCol/><w:gridCol/></w:tblGrid>
          <w:tr>
            <w:trPr><w:tblHeader/></w:trPr>
            <w:tc><w:p><w:r><w:t>**</w:t></w:r></w:p></w:tc>
            <w:tc><w:tcPr><w:gridSpan w:val="2"/></w:tcPr><w:p><w:r><w:t>Объединённый заголовок</w:t></w:r></w:p></w:tc>
          </w:tr>
          <w:tr>
            <w:tc><w:tcPr><w:vMerge w:val="restart"/></w:tcPr><w:p><w:r><w:t>A</w:t></w:r></w:p></w:tc>
            <w:tc><w:p><w:r><w:t>ячейка с </w:t></w:r><w:r><w:rPr><w:rFonts w:ascii="Menlo"/></w:rPr><w:t>code()</w:t></w:r></w:p></w:tc>
            <w:tc><w:p><w:r><w:t>`x`</w:t></w:r></w:p></w:tc>
          </w:tr>
          <w:tr>
            <w:tc><w:tcPr><w:vMerge/></w:tcPr><w:p/></w:tc>
            <w:tc><w:p><w:r><w:t>B</w:t></w:r></w:p></w:tc>
            <w:tc><w:p/></w:tc>
          </w:tr>
        </w:tbl>
        <w:sdt><w:sdtPr><w:alias w:val="note"/></w:sdtPr><w:sdtContent>
          <w:p><w:r><w:t>Текст из content control</w:t></w:r></w:p>
        </w:sdtContent></w:sdt>
        <w:p><w:ins w:id="1"><w:r><w:t>Вставка принята</w:t></w:r></w:ins><w:del w:id="2"><w:r><w:delText>Удаление скрыто</w:delText></w:r></w:del></w:p>
        <mc:AlternateContent>
          <mc:Choice Requires="w"><w:p><w:r><w:t>Выбранный вариант</w:t></w:r></w:p></mc:Choice>
          <mc:Fallback><w:p><w:r><w:t>Запасной вариант</w:t></w:r></w:p></mc:Fallback>
        </mc:AlternateContent>
        <w:p><w:r><w:t>Ссылка: </w:t></w:r><w:hyperlink r:id="rIdLink"><w:r><w:t>пример</w:t></w:r></w:hyperlink><w:r><w:t> и </w:t></w:r><w:hyperlink r:id="rIdBad"><w:r><w:t>плохая</w:t></w:r></w:hyperlink></w:p>
        <w:p><w:r><w:t>Формула: </w:t></w:r><m:oMath><m:r><m:t>x</m:t></m:r><m:r><m:t>+</m:t></m:r><m:r><m:t>1</m:t></m:r></m:oMath><w:r><w:footnoteReference w:id="3"/></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="H1"/></w:pPr><w:r><w:t>Вопрос 02. Ссылки</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="H2"/></w:pPr><w:r><w:t>Ответ</w:t></w:r></w:p>
        <w:p><w:r><w:t>Текст второго вопроса</w:t></w:r></w:p>
        """
        let files: [String: Data] = [
            "word/styles.xml": Data(styles.utf8),
            "word/numbering.xml": Data(numbering.utf8),
            "word/_rels/document.xml.rels": Data(rels.utf8),
            "word/footnotes.xml": Data(footnotes.utf8)
        ]
        let url = try makeDocx(files: files, documentXML: wrapDocument(body))
        let result = try await parse(url)
        let doc = result.document

        XCTAssertEqual(doc.title, "Мой конспект")
        XCTAssertEqual(doc.subtitle, "Курс C++")
        XCTAssertEqual(doc.topics.count, 2, "TOC entries must not create topics")
        XCTAssertEqual(result.stats.tocEntryCount, 2)
        XCTAssertEqual(doc.topics[0].title, "Вопрос 01. Указатели")
        XCTAssertEqual(doc.topics[0].metadata, "Лекции: 01")
        XCTAssertEqual(doc.topics[0].sections.map(\.title), ["Краткий ответ", "Таблица"])
        XCTAssertEqual(doc.topics[1].sections.first?.blocks.count, 1)

        let blocks = doc.topics[0].sections[0].blocks
        guard case .paragraph(let inline)? = blocks.first else { return XCTFail("Ожидался абзац") }
        XCTAssertEqual(inline.plainText, "Код std::vector и literal `backtick`")
        XCTAssertEqual(inline.first { $0.text == "std::vector" }?.code, true)
        XCTAssertEqual(inline.first { $0.text == "std::vector" }?.bold, true)
        XCTAssertTrue(inline.plainText.contains("`backtick`"))

        guard case .list(let firstList)? = blocks.dropFirst().first else { return XCTFail("Ожидался маркированный список") }
        XCTAssertFalse(firstList.ordered)
        XCTAssertEqual(firstList.items.map(\.marker), ["•", "◦"])
        XCTAssertEqual(firstList.items.map(\.level), [0, 1])
        XCTAssertEqual(firstList.items[0].spans.plainText, "Первый пункт с int*")
        XCTAssertEqual(firstList.items[0].spans.first { $0.text == "int*" }?.code, true)

        let secondList = blocks.compactMap { block -> ListBlock? in
            if case .list(let list) = block, list.ordered { return list }
            return nil
        }.first
        XCTAssertEqual(secondList?.items.map(\.marker), ["1.", "a)"])
        XCTAssertEqual(secondList?.items.map(\.level), [0, 1])

        let codeText = blocks.compactMap { block -> String? in
            if case .code(let text, _) = block { return text }
            return nil
        }.first
        XCTAssertEqual(codeText, "int main() {\n    return 0;\n\n}")

        guard case .table(let table)? = doc.topics[0].sections[1].allBlocks().first else { return XCTFail("Ожидалась таблица") }
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.header?.cells.count, 2)
        XCTAssertEqual(table.header?.cells[1].colSpan, 2)
        XCTAssertEqual(table.header?.cells[0].plainText, "**")
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.rows[0].cells[0].rowSpan, 2)
        XCTAssertEqual(table.rows[0].cells[1].spans.first { $0.text == "code()" }?.code, true)
        XCTAssertEqual(table.rows[0].cells[2].plainText, "`x`")
        XCTAssertEqual(result.stats.emptyTableCellCount, 1)

        let remaining = doc.topics[0].sections[1].blocks
        let plainTexts = remaining.compactMap { block -> String? in
            if case .paragraph(let spans) = block { return spans.plainText }
            return nil
        }
        XCTAssertTrue(plainTexts.contains("Текст из content control"))
        XCTAssertTrue(plainTexts.contains("Вставка принята"))
        XCTAssertFalse(plainTexts.contains { $0.contains("Удаление скрыто") })
        XCTAssertTrue(plainTexts.contains("Выбранный вариант"))
        XCTAssertFalse(plainTexts.contains("Запасной вариант"))

        let linkParagraph = remaining.compactMap { block -> [InlineSpan]? in
            if case .paragraph(let spans) = block, spans.plainText.contains("Ссылка:") { return spans }
            return nil
        }.first
        XCTAssertEqual(linkParagraph?.first { $0.text == "пример" }?.link, "https://example.org/learn")
        XCTAssertNil(linkParagraph?.first { $0.text == "плохая" }?.link)

        let formulaParagraph = remaining.compactMap { block -> [InlineSpan]? in
            if case .paragraph(let spans) = block, spans.plainText.contains("Формула:") { return spans }
            return nil
        }.first
        XCTAssertEqual(formulaParagraph?.first { $0.footnoteId != nil }?.text, "[1]")
        XCTAssertEqual(doc.footnotes, [Footnote(id: "fn-3", text: "Текст сноски")])
        XCTAssertTrue(remaining.contains { block in
            if case .equation(let text, _, _) = block { return text.contains("x") && text.contains("1") }
            return false
        })
        XCTAssertTrue(result.diagnostics.contains { $0.code == "formula_fallback" })
        XCTAssertEqual(result.stats.backtickCount, 4)
        XCTAssertEqual(result.stats.inlineCodeParagraphCount, 2)
        XCTAssertEqual(result.stats.inlineCodeTableCellCount, 1)
        XCTAssertEqual(result.stats.listBulletCount, 1)
        XCTAssertEqual(result.stats.listCircleCount, 1)
        XCTAssertEqual(result.stats.errorCount, 0)
    }

    // MARK: - Relationship-driven main part & localized styles

    func testMainPartFromRelationshipAndLocalizedHeadingStyles() async throws {
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="1" w:default="1"><w:name w:val="Обычный"/></w:style>
          <w:style w:type="paragraph" w:styleId="2"><w:name w:val="Заголовок 1"/><w:basedOn w:val="1"/></w:style>
          <w:style w:type="paragraph" w:styleId="3"><w:name w:val="Заголовок 2"/><w:basedOn w:val="2"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>
        </w:styles>
        """
        let docBody = """
        <w:p><w:r><w:t>Документ без профиля</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="2"/></w:pPr><w:r><w:t>Тема A</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="3"/></w:pPr><w:r><w:t>Раздел A1</w:t></w:r></w:p>
        <w:p><w:r><w:t>Текст A1</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="2"/></w:pPr><w:r><w:t>Тема B</w:t></w:r></w:p>
        <w:p><w:r><w:t>Текст B</w:t></w:r></w:p>
        """
        let mainPath = "custom/content/main.xml"
        let mainRelsPath = "custom/content/_rels/main.xml.rels"
        let files: [String: Data] = [
            "custom/styles.xml": Data(styles.utf8),
            mainRelsPath: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="r1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="../styles.xml"/>
            </Relationships>
            """.utf8)
        ]
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Override PartName="/custom/content/main.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """
        let url = try makeDocx(
            files: files,
            documentPath: mainPath,
            documentXML: wrapDocument(docBody),
            contentTypes: contentTypes
        )
        let result = try await parse(url)
        let doc = result.document
        // No exam-style H1 => fallback treats every H1 as a topic.
        XCTAssertEqual(doc.topics.map(\.title), ["Тема A", "Тема B"])
        // Localized "Заголовок 1"/"Заголовок 2" recognized via style names/basedOn.
        XCTAssertEqual(result.stats.sectionCount, 2)
        XCTAssertEqual(result.stats.subsectionCount, 0)
    }

    // MARK: - Compatibility

    func testStrictOOXMLNamespacesAreSupported() async throws {
        let strictW = "http://purl.oclc.org/ooxml/wordprocessingml/main"
        let strictRel = "http://purl.oclc.org/ooxml/officeDocument/relationships"
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:styles xmlns:w="\(strictW)">
          <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>
        </w:styles>
        """
        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(strictW)">
          <w:body>
            <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Вопрос 01. Strict OOXML</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>Краткий ответ</w:t></w:r></w:p>
            <w:p><w:r><w:t>Строгий текст ответа</w:t></w:r></w:p>
          </w:body>
        </w:document>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="\(strictRel)/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        let files: [String: Data] = [
            "word/styles.xml": Data(styles.utf8),
            "word/_rels/document.xml.rels": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rIdStyles" Type="\(strictRel)/styles" Target="styles.xml"/>
            </Relationships>
            """.utf8)
        ]
        let url = try makeDocx(files: files, documentXML: documentXML, rootRels: rootRels)
        let result = try await parse(url)
        XCTAssertEqual(result.document.topics.map(\.title), ["Вопрос 01. Strict OOXML"])
        XCTAssertEqual(result.document.topics.first?.sections.map(\.title), ["Краткий ответ"])
        guard case .paragraph(let spans)? = result.document.topics.first?.sections.first?.blocks.first else {
            return XCTFail("Ожидался абзац")
        }
        XCTAssertEqual(spans.plainText, "Строгий текст ответа")
        XCTAssertEqual(result.stats.errorCount, 0)
    }

    // MARK: - Producer compatibility (LibreOffice / Google Docs)

    func testProducerCompatibilityLibreOfficeWriterPackage() async throws {
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="Standard" w:default="1"><w:name w:val="Standard"/></w:style>
          <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="Heading 1"/><w:basedOn w:val="Standard"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="Heading 2"/><w:basedOn w:val="Standard"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>
          <w:style w:type="character" w:styleId="Code"><w:name w:val="Code"/><w:rPr><w:rFonts w:ascii="Liberation Mono" w:hAnsi="Liberation Mono"/></w:rPr></w:style>
        </w:styles>
        """
        let numbering = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:abstractNum w:abstractNumId="0">
            <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/></w:lvl>
            <w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="◦"/></w:lvl>
          </w:abstractNum>
          <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
        </w:numbering>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>
          <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings" Target="settings.xml"/>
          <Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/fontTable" Target="fontTable.xml"/>
        </Relationships>
        """
        let body = """
        <w:p><w:r><w:t>Конспект LibreOffice</w:t></w:r></w:p>
        <w:p><w:r><w:t>Курс C++</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Вопрос 01. Указатели</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>Краткий ответ</w:t></w:r></w:p>
        <w:p><w:r><w:t>Указатель хранит адрес, например </w:t></w:r><w:r><w:rPr><w:rStyle w:val="Code"/></w:rPr><w:t>int* p</w:t></w:r><w:r><w:t>.</w:t></w:r></w:p>
        <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Первый пункт</w:t></w:r></w:p>
        <w:p><w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Вложенный пункт</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>Пример</w:t></w:r></w:p>
        <w:p><w:pPr><w:ind w:left="360"/></w:pPr><w:r><w:rPr><w:rStyle w:val="Code"/></w:rPr><w:t xml:space="preserve">int main() {</w:t><w:br/><w:t xml:space="preserve">    return 0;</w:t><w:br/><w:t>}</w:t></w:r></w:p>
        <w:tbl>
          <w:tblPr><w:tblLook w:firstRow="1"/></w:tblPr>
          <w:tblGrid><w:gridCol/><w:gridCol/></w:tblGrid>
          <w:tr><w:tc><w:p><w:r><w:t>Имя</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Значение</w:t></w:r></w:p></w:tc></w:tr>
          <w:tr><w:tc><w:p><w:r><w:rPr><w:rStyle w:val="Code"/></w:rPr><w:t>p</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>адрес</w:t></w:r></w:p></w:tc></w:tr>
        </w:tbl>
        <w:sectPr/>
        """
        let files: [String: Data] = [
            "word/styles.xml": Data(styles.utf8),
            "word/numbering.xml": Data(numbering.utf8),
            "word/settings.xml": Data("<?xml version=\"1.0\"?><w:settings xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"/>".utf8),
            "word/fontTable.xml": Data("<?xml version=\"1.0\"?><w:fonts xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"/>".utf8),
            "word/_rels/document.xml.rels": Data(rels.utf8)
        ]
        let url = try makeDocx(files: files, documentXML: wrapDocument(body))
        let result = try await parse(url)
        let doc = result.document
        XCTAssertEqual(doc.title, "Конспект LibreOffice")
        XCTAssertEqual(doc.topics.map(\.title), ["Вопрос 01. Указатели"])
        XCTAssertEqual(doc.topics[0].sections.map(\.title), ["Краткий ответ", "Пример"])
        let quick = doc.topics[0].sections[0].blocks
        XCTAssertTrue(quick.contains { block in
            if case .list(let list) = block { return list.items.count == 2 && list.items[0].marker == "•" && list.items[1].marker == "◦" }
            return false
        })
        XCTAssertTrue(quick.contains { block in
            if case .paragraph(let spans) = block { return spans.first { $0.text == "int* p" }?.code == true }
            return false
        })
        let example = doc.topics[0].sections[1].blocks
        XCTAssertTrue(example.contains { block in
            if case .code(let text, _) = block { return text.contains("int main()") && text.contains("    return 0;") }
            return false
        })
        let table = example.compactMap { block -> TableBlock? in
            if case .table(let t) = block { return t }
            return nil
        }.first
        XCTAssertEqual(table?.header?.cells.map(\.plainText), ["Имя", "Значение"])
        XCTAssertEqual(table?.rows.first?.cells.first?.spans.first?.code, true)
        XCTAssertEqual(result.diagnostics.filter { $0.severity == .error }, [])
    }

    func testProducerCompatibilityGoogleDocsExport() async throws {
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
          <Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>
        </Types>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="Normal" w:default="1"><w:name w:val="Normal"/></w:style>
          <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="Heading 1"/><w:basedOn w:val="Normal"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="Heading 2"/><w:basedOn w:val="Normal"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>
        </w:styles>
        """
        let numbering = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:abstractNum w:abstractNumId="1">
            <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/></w:lvl>
          </w:abstractNum>
          <w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>
        </w:numbering>
        """
        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
                    xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
                    mc:Ignorable="w14">
          <w:body>
            <w:p><w:r><w:t>Google Docs конспект</w:t></w:r></w:p>
            <w:p><w:r><w:t>Экспорт курса</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Вопрос 01. Ссылки</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>Краткий ответ</w:t></w:r></w:p>
            <w:p><w:r><w:t>Ссылка — псевдоним объекта, например </w:t></w:r><w:r><w:rPr><w:rFonts w:ascii="Roboto Mono" w:hAnsi="Roboto Mono"/></w:rPr><w:t>int&amp; r</w:t></w:r><w:r><w:t>.</w:t></w:r></w:p>
            <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="2"/></w:numPr></w:pPr><w:r><w:t>Ссылку нужно инициализировать</w:t></w:r></w:p>
            <w:tbl>
              <w:tblPr><w:tblLook w:firstRow="1"/></w:tblPr>
              <w:tblGrid><w:gridCol/><w:gridCol/></w:tblGrid>
              <w:tr><w:tc><w:p><w:r><w:t>Термин</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Описание</w:t></w:r></w:p></w:tc></w:tr>
              <w:tr><w:tc><w:p><w:r><w:t>reference</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>псевдоним</w:t></w:r></w:p></w:tc></w:tr>
            </w:tbl>
            <w:sectPr><w:pgSz w:w="11906" w:h="16838"/></w:sectPr>
          </w:body>
        </w:document>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdDoc" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        let docRels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
          <Relationship Id="rIdNum" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>
        </Relationships>
        """
        let files: [String: Data] = [
            "word/styles.xml": Data(styles.utf8),
            "word/numbering.xml": Data(numbering.utf8),
            "word/_rels/document.xml.rels": Data(docRels.utf8)
        ]
        let url = try makeDocx(
            files: files,
            documentXML: documentXML,
            contentTypes: contentTypes,
            rootRels: rootRels
        )
        let result = try await parse(url)
        let doc = result.document
        XCTAssertEqual(doc.title, "Google Docs конспект")
        XCTAssertEqual(doc.topics.map(\.title), ["Вопрос 01. Ссылки"])
        XCTAssertEqual(doc.topics[0].sections.map(\.title), ["Краткий ответ"])
        let blocks = doc.topics[0].sections[0].blocks
        XCTAssertTrue(blocks.contains { block in
            if case .paragraph(let spans) = block {
                return spans.plainText.contains("Ссылка — псевдоним") && spans.first { $0.text == "int& r" }?.code == true
            }
            return false
        })
        XCTAssertTrue(blocks.contains { block in
            if case .list(let list) = block { return list.items.first?.marker == "•" && list.items.first?.spans.plainText == "Ссылку нужно инициализировать" }
            return false
        })
        let table = blocks.compactMap { block -> TableBlock? in
            if case .table(let t) = block { return t }
            return nil
        }.first
        XCTAssertEqual(table?.header?.cells.map(\.plainText), ["Термин", "Описание"])
        XCTAssertEqual(table?.rows.first?.cells.map(\.plainText), ["reference", "псевдоним"])
        XCTAssertEqual(result.diagnostics.filter { $0.severity == .error }, [])
    }

    // MARK: - Security and negative tests

    func testInvalidZipEmptyAndNotOOXML() async throws {
        let badURL = FileManager.default.temporaryDirectory.appendingPathComponent("broken-\(UUID().uuidString).docx")
        try Data("not a zip".utf8).write(to: badURL)
        defer { try? FileManager.default.removeItem(at: badURL) }
        do {
            _ = try await DocxParser().parse(url: badURL)
            XCTFail("Должна быть ошибка")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "invalid_zip")
        }

        let emptyURL = FileManager.default.temporaryDirectory.appendingPathComponent("empty-\(UUID().uuidString).docx")
        try Data().write(to: emptyURL)
        defer { try? FileManager.default.removeItem(at: emptyURL) }
        do {
            _ = try await DocxParser().parse(url: emptyURL)
            XCTFail("Должна быть ошибка")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "empty_file")
        }

        let weird = try makeDocx(files: ["hello.txt": Data("hi".utf8)], documentXML: nil, contentTypes: "<?xml version=\"1.0\"?><Types/>")
        // makeDocx adds default Content_Types only if absent; attempt to create without [Content_Types] explicitly.
        _ = weird
        try? FileManager.default.removeItem(at: weird)

        let noCTURL = FileManager.default.temporaryDirectory.appendingPathComponent("noct-\(UUID().uuidString).docx")
        let archive = try Archive(url: noCTURL, accessMode: .create)
        let data = Data("hello".utf8)
        try archive.addEntry(with: "hello.txt", type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
            data.subdata(in: Int(position)..<(Int(position) + size))
        }
        do {
            _ = try await DocxParser().parse(url: noCTURL)
            XCTFail("Должна быть ошибка")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "not_ooxml")
        }
        try? FileManager.default.removeItem(at: noCTURL)
    }

    func testDTDAndEntityRejected() async throws {
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE foo [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>&xxe;</w:t></w:r></w:p></w:body></w:document>
        """
        let url = try makeDocx(files: [:], documentXML: xml)
        do {
            _ = try await parse(url)
            XCTFail("DTD должен быть запрещён")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "xml_malformed")
        }
    }

    func testMacroEncryptedAndDocmRejected() async throws {
        let docmURL = try makeDocx(
            files: ["word/vbaProject.bin": Data([1, 2, 3])],
            extension: "docm",
            documentXML: wrapDocument("<w:p><w:r><w:t>x</w:t></w:r></w:p>")
        )
        do {
            _ = try await parse(docmURL)
            XCTFail("docm должен быть отклонён")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "macro_enabled")
        }

        let macroURL = try makeDocx(
            files: ["word/vbaProject.bin": Data([1, 2, 3])],
            documentXML: wrapDocument("<w:p><w:r><w:t>x</w:t></w:r></w:p>")
        )
        do {
            _ = try await parse(macroURL)
            XCTFail("vbaProject.bin должен быть отклонён")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "macro_enabled")
        }

        let encURL = try makeDocx(
            files: ["EncryptionInfo": Data([1, 2, 3]), "EncryptedPackage": Data([4, 5, 6])],
            documentXML: wrapDocument("<w:p><w:r><w:t>x</w:t></w:r></w:p>")
        )
        do {
            _ = try await parse(encURL)
            XCTFail("Шифрование должно быть отклонено")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "encrypted")
        }
    }

    func testPathTraversalRejected() async throws {
        let url = try makeDocx(
            files: ["../evil.txt": Data("x".utf8)],
            documentXML: wrapDocument("<w:p><w:r><w:t>x</w:t></w:r></w:p>")
        )
        do {
            _ = try await parse(url)
            XCTFail("Path traversal должен быть отклонён")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "limit_exceeded")
        }
    }

    func testZipBombAndLimitsRejected() async throws {
        let big = Data(repeating: 0, count: 2_000_000)
        let zipURL = FileManager.default.temporaryDirectory.appendingPathComponent("bomb-\(UUID().uuidString).docx")
        let archive = try Archive(url: zipURL, accessMode: .create)
        try archive.addEntry(with: "word/document.xml", type: .file, uncompressedSize: Int64(big.count), compressionMethod: .deflate) { position, size in
            big.subdata(in: Int(position)..<(Int(position) + size))
        }
        var options = ParseOptions.default
        options.maxCompressionRatio = 10
        do {
            _ = try await DocxParser().parse(url: zipURL, options: options)
            XCTFail("Zip bomb должен быть отклонён")
        } catch let error as ParserError {
            XCTAssertTrue(error.code == "limit_exceeded" || error.code == "not_ooxml")
        }
        try? FileManager.default.removeItem(at: zipURL)

        let maxEntries = try makeDocx(
            files: ["a.txt": Data("a".utf8), "b.txt": Data("b".utf8), "c.txt": Data("c".utf8)],
            documentXML: wrapDocument("<w:p><w:r><w:t>x</w:t></w:r></w:p>")
        )
        var entryOptions = ParseOptions.default
        entryOptions.maxEntries = 3
        do {
            _ = try await DocxParser().parse(url: maxEntries, options: entryOptions)
            XCTFail("Лимит записей должен сработать")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "limit_exceeded")
        }
        try? FileManager.default.removeItem(at: maxEntries)

        let hugeXML = "\u{0}" // just ensure option works separately with synthetic doc size
        _ = hugeXML
        var smallXML = ParseOptions.default
        smallXML.maxXMLBytes = 100
        let xmlURL = try makeDocx(
            files: [:],
            documentXML: wrapDocument("<w:p><w:r><w:t>\(String(repeating: "x", count: 500))</w:t></w:r></w:p>")
        )
        do {
            _ = try await DocxParser().parse(url: xmlURL, options: smallXML)
            XCTFail("Лимит XML должен сработать")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "limit_exceeded")
        }
        try? FileManager.default.removeItem(at: xmlURL)
    }

    func testCancelledTask() async throws {
        let url = try makeDocx(files: [:], documentXML: wrapDocument("<w:p><w:r><w:t>x</w:t></w:r></w:p>"))
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DocxParser().parse(url: url)
        }
        do {
            _ = try await task.value
            XCTFail("Отменённая задача должна бросить cancelled")
        } catch let error as ParserError {
            XCTAssertEqual(error.code, "cancelled")
        } catch is CancellationError {
            // acceptable
        }
    }

    // MARK: - P1 image, equation, links, footnotes

    private let tinyPNGBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2nZkAAAAASUVORK5CYII="

    private func makePNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = context.makeImage() else {
            throw NSError(domain: "SyntheticDocxTests", code: 1)
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            throw NSError(domain: "SyntheticDocxTests", code: 2)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "SyntheticDocxTests", code: 3)
        }
        return data as Data
    }

    private func imageDocument(target: String, relationshipId: String) -> String {
        _ = target
        let drawing = """
        <w:r><w:drawing><wp:inline>
          <wp:extent cx="100" cy="100"/>
          <wp:docPr id="1" name="pic" descr="Крупная картинка"/>
          <a:graphic><a:graphicData><pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
            <pic:blipFill><a:blip r:embed="\(relationshipId)"/></pic:blipFill>
          </pic:pic></a:graphicData></a:graphic>
        </wp:inline></w:drawing></w:r>
        """
        let body = """
        <w:p><w:r><w:t>Документ с крупной картинкой</w:t></w:r></w:p>
        <w:p><w:r><w:t>Вопрос 01. Изображения</w:t></w:r></w:p>
        <w:p><w:r><w:t>Лекции: 02</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Раздел</w:t></w:r></w:p>
        <w:p>\(drawing)</w:p>
        """
        return wrapDocument(body)
    }

    func testGiantImageIsDownsampledAndOversizedImageRejected() async throws {
        let hugePNG = try makePNG(width: 96, height: 64)
        let giantURL = try makeDocx(
            files: [
                "word/media/giant.png": hugePNG,
                "word/_rels/document.xml.rels": Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                  <Relationship Id="imgGiant" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/giant.png"/>
                </Relationships>
                """.utf8)
            ],
            documentXML: imageDocument(target: "media/giant.png", relationshipId: "imgGiant")
        )
        var downsampleOptions = ParseOptions.default
        downsampleOptions.maxImagePixels = 16
        let downsampleResult = try await parse(giantURL, options: downsampleOptions)
        XCTAssertEqual(downsampleResult.document.assets.count, 1)
        XCTAssertEqual(downsampleResult.document.assets[0].width, 16)
        XCTAssertEqual(downsampleResult.document.assets[0].height, 11)
        XCTAssertNotNil(downsampleResult.assetData[downsampleResult.document.assets[0].id])
        XCTAssertFalse(downsampleResult.diagnostics.contains { $0.code == "image_too_large" })

        let rejectedURL = try makeDocx(
            files: [
                "word/media/giant.png": hugePNG,
                "word/_rels/document.xml.rels": Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                  <Relationship Id="imgGiant" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/giant.png"/>
                </Relationships>
                """.utf8)
            ],
            documentXML: imageDocument(target: "media/giant.png", relationshipId: "imgGiant")
        )
        var rejectOptions = ParseOptions.default
        rejectOptions.maxImageBytes = max(1, hugePNG.count - 1)
        let rejectResult = try await parse(rejectedURL, options: rejectOptions)
        XCTAssertTrue(rejectResult.document.assets.isEmpty)
        XCTAssertTrue(rejectResult.assetData.isEmpty)
        XCTAssertTrue(rejectResult.diagnostics.contains { $0.code == "image_too_large" })
        let blocks = rejectResult.document.topics[0].sections[0].blocks
        XCTAssertTrue(blocks.contains { block in
            if case .unsupported(let kind, let alt, let id) = block {
                return kind == "image" && alt == "Крупная картинка" && id != nil
            }
            return false
        })
    }

    func testImageDeduplicationAltTextAndCorruptFallback() async throws {
        let png = Data(base64Encoded: tinyPNGBase64)!
        let rels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="img1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/pixel.png"/>
          <Relationship Id="img2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/pixel-copy.png"/>
          <Relationship Id="imgBad" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/broken.png"/>
          <Relationship Id="imgExt" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="https://example.org/x.png" TargetMode="External"/>
        </Relationships>
        """
        let drawing = """
        <w:r><w:drawing><wp:inline>
          <wp:extent cx="100" cy="100"/>
          <wp:docPr id="1" name="pic" descr="Альт текст"/>
          <a:graphic><a:graphicData><pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
            <pic:blipFill><a:blip r:embed="IMG_ID"/></pic:blipFill>
          </pic:pic></a:graphicData></a:graphic>
        </wp:inline></w:drawing></w:r>
        """
        let body = """
        <w:p><w:r><w:t>Документ с картинками</w:t></w:r></w:p>
        <w:p><w:r><w:t>Вопрос 01. Графика</w:t></w:r></w:p>
        <w:p><w:r><w:t>Лекции: 01</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Раздел</w:t></w:r></w:p>
        <w:p>\(drawing.replacingOccurrences(of: "IMG_ID", with: "img1"))</w:p>
        <w:p>\(drawing.replacingOccurrences(of: "IMG_ID", with: "img2"))</w:p>
        <w:p>\(drawing.replacingOccurrences(of: "IMG_ID", with: "imgBad"))</w:p>
        <w:p>\(drawing.replacingOccurrences(of: "IMG_ID", with: "imgExt"))</w:p>
        """
        let files: [String: Data] = [
            "word/_rels/document.xml.rels": Data(rels.utf8),
            "word/media/pixel.png": png,
            "word/media/pixel-copy.png": png,
            "word/media/broken.png": Data("broken".utf8)
        ]
        let url = try makeDocx(files: files, documentXML: wrapDocument(body))
        let result = try await parse(url)
        let doc = result.document
        XCTAssertEqual(doc.assets.count, 1, "Одинаковые изображения должны дедуплицироваться")
        XCTAssertEqual(doc.assets[0].mime, "image/png")
        XCTAssertEqual(doc.assets[0].width, 1)
        XCTAssertEqual(result.assetData[doc.assets[0].id], png)
        let blocks = doc.topics[0].sections[0].blocks
        let images = blocks.compactMap { block -> (String, String?, Int?, Int?)? in
            if case .image(let id, let alt, let w, let h) = block { return (id, alt, w, h) }
            return nil
        }
        XCTAssertEqual(images.count, 2)
        XCTAssertEqual(images[0].1, "Альт текст")
        XCTAssertEqual(images[0].0, images[1].0)
        XCTAssertTrue(blocks.contains { block in
            if case .unsupported(let kind, _, let id) = block { return kind == "image" && id != nil }
            return false
        })
        XCTAssertTrue(result.diagnostics.contains { $0.code == "image_corrupted" })
        XCTAssertTrue(result.diagnostics.contains { $0.code == "unsupported_object" })
    }
}
