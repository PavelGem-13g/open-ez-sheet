import XCTest
import EZSheetCore
@testable import FormatKit

final class FormatKitTests: XCTestCase {
    private func makeParser(ocr: MockOCREngine = MockOCREngine()) -> DocumentParser {
        DocumentParser(ocrEngine: ocr)
    }

    private func allBlocks(_ document: NormalizedDocument) -> [Block] {
        var blocks = document.frontMatter
        func visit(_ section: SectionNode) {
            blocks.append(contentsOf: section.blocks)
            for child in section.children { visit(child) }
        }
        for topic in document.topics {
            for section in topic.sections { visit(section) }
        }
        return blocks
    }

    private func allText(_ document: NormalizedDocument) -> String {
        var parts: [String] = [document.title, document.subtitle ?? ""]
        parts.append(contentsOf: document.frontMatter.map(\.plainText))
        for topic in document.topics {
            parts.append(topic.title)
            func visit(_ section: SectionNode) {
                parts.append(section.title)
                parts.append(contentsOf: section.blocks.map(\.plainText))
                section.children.forEach(visit)
            }
            topic.sections.forEach(visit)
        }
        return parts.joined(separator: "\n")
    }

    // MARK: - Registry and detection

    func testRegistryContainsAllFormatsAndVersions() {
        let expected: Set<ImportFormat> = [.docx, .tex, .texz, .pdf, .doc, .txt, .markdown, .rtf, .html, .odt, .epub, .fb2, .image]
        XCTAssertEqual(Set(FormatRegistry.all.map(\.format)), expected)
        XCTAssertEqual(FormatRegistry.descriptor(for: .markdown).parserVersion, "md-\(ParserInfo.version)")
        XCTAssertEqual(FormatRegistry.descriptor(for: .image).parserVersion, "ocr-\(ParserInfo.version)")
        for descriptor in FormatRegistry.all {
            XCTAssertFalse(descriptor.extensions.isEmpty)
            XCTAssertFalse(descriptor.displayName.isEmpty)
            XCTAssertTrue(descriptor.parserVersion.contains(ParserInfo.version))
        }
    }

    func testDetectsByMagicAndReportsExtensionMismatch() async throws {
        let writer = try FixtureWriter()
        let pdf = PDFFixture.makePDF(text: "Magic PDF text")
        let url = try writer.write(pdf, name: "renamed.txt")
        let parser = makeParser()
        let detected = try parser.detectFormat(url: url)
        XCTAssertEqual(detected.format, .pdf)
        XCTAssertFalse(detected.extensionMatches)
        let result = try await parser.parse(url: url)
        XCTAssertEqual(result.format, "pdf")
        XCTAssertEqual(result.parserVersion, "pdf-\(ParserInfo.version)")
        XCTAssertTrue(result.diagnostics.contains { $0.code == "format_extension_mismatch" })
    }

    func testRejectsMacroExtensionAndUnsupportedZipDocument() async throws {
        let writer = try FixtureWriter()
        let docm = try writer.write(Data("not a doc".utf8), name: "file.docm")
        do {
            _ = try await makeParser().parse(url: docm)
            XCTFail("Expected macroEnabled")
        } catch let error as ParserError {
            XCTAssertEqual(error, .macroEnabled)
        }
        let xlsx = try writer.write(TestZipBuilder.build([.init(path: "[Content_Types].xml", data: Data("<Types/>".utf8), compress: false), .init(path: "xl/workbook.xml", data: Data("<workbook/>".utf8), compress: false)]), name: "table.xlsx")
        do {
            _ = try await makeParser().parse(url: xlsx)
            XCTFail("Expected unsupportedFormat")
        } catch let error as ParserError {
            if case .unsupportedFormat = error {} else { XCTFail("wrong error \(error)") }
        }
    }

    // MARK: - TXT / Markdown

    func testTXTUTF8AndWindows1251WithLists() async throws {
        let writer = try FixtureWriter()
        let text = "Вопрос 1. Основы\n\nЭто первый абзац,\nкоторый продолжается.\nНовый абзац.\n\n• Первый пункт\n2. Второй пункт\n"
        let utf8URL = try writer.write(text, name: "plain.txt")
        let result = try await makeParser().parse(url: utf8URL)
        XCTAssertEqual(result.format, "txt")
        XCTAssertEqual(result.parserVersion, "txt-\(ParserInfo.version)")
        let doc = result.document
        XCTAssertEqual(doc.topics.first?.title, "Вопрос 1. Основы")
        XCTAssertTrue(allText(doc).contains("Это первый абзац, который продолжается."))
        XCTAssertTrue(allText(doc).contains("Новый абзац."))
        XCTAssertGreaterThanOrEqual(result.stats.listItemCount, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: utf8URL.path))

        let cp1251URL = try writer.write(text, name: "legacy.txt", encoding: FormatText.windows1251)
        let legacy = try await makeParser().parse(url: cp1251URL)
        XCTAssertTrue(allText(legacy.document).contains("Вопрос 1"))
        XCTAssertTrue(legacy.diagnostics.contains { $0.code == "encoding_ambiguous" })
    }

    func testMarkdownStructureFormattingTableCodeAndFootnotes() async throws {
        let writer = try FixtureWriter()
        let markdown = """
        ---
        title: Конспект по физике
        author: Иван Петров
        ---

        # Вопрос 1. Кинематика

        ## Скорость

        Текст с **жирным**, *курсивом*, `кодом` и [ссылкой](https://example.com/a).

        ```swift
        let x = 1
        ```

        | Величина | Формула |
        | --- | --- |
        | Путь | s = vt |

        - Первый
        - Второй

        1. Один
        2. Два

        Сноска[^1].

        [^1]: Текст сноски.
        """
        let url = try writer.write(markdown, name: "notes.md")
        let result = try await makeParser().parse(url: url)
        XCTAssertEqual(result.format, "markdown")
        XCTAssertEqual(result.parserVersion, "md-\(ParserInfo.version)")
        XCTAssertEqual(result.document.title, "Конспект по физике")
        XCTAssertEqual(result.document.subtitle, "Иван Петров")
        XCTAssertEqual(result.stats.tableCount, 1)
        XCTAssertGreaterThanOrEqual(result.stats.codeBlockCount, 1)
        XCTAssertGreaterThanOrEqual(result.stats.listItemCount, 4)
        XCTAssertEqual(result.stats.topicCount, 1)
        let blocks = allBlocks(result.document)
        XCTAssertTrue(blocks.contains { block in
            if case .paragraph(let spans) = block {
                return spans.contains { $0.text.contains("жирным") && $0.bold == true }
                    && spans.contains { $0.text == "кодом" && $0.code == true }
                    && spans.contains { $0.link == "https://example.com/a" }
            }
            return false
        })
        XCTAssertFalse(result.document.footnotes.isEmpty)
    }

    func testMarkdownExternalImageIsNotLoaded() async throws {
        let writer = try FixtureWriter()
        let url = try writer.write("# Тема 1\n\n![схема](https://example.com/x.png)\n", name: "img.md")
        let result = try await makeParser().parse(url: url)
        XCTAssertTrue(result.diagnostics.contains { $0.code == "md_remote_image" })
        XCTAssertTrue(allText(result.document).contains("[изображение: схема]"))
    }

    // MARK: - HTML

    func testHTMLStructureScriptsTablesAndEntities() async throws {
        let writer = try FixtureWriter()
        let html = """
        <!doctype html>
        <html><head><title>HTML документ</title>
        <style>.hidden { color: red; }</style>
        <script>alert('xss')</script></head>
        <body>
        <h1>Вопрос 1. HTML</h1>
        <p>Привет &laquo;мир&raquo; <b>жирно</b> <sub>н</sub> &amp; <a href="https://example.com">ссылка</a>.</p>
        <h2>Список</h2>
        <ul><li>Первый</li><li>Второй</li></ul>
        <h2>Таблица</h2>
        <table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td>1</td><td>2</td></tr></tbody></table>
        <img src="https://example.com/pic.png" alt="внешняя">
        <iframe src="https://example.com"></iframe>
        </body></html>
        """
        let url = try writer.write(html, name: "page.html")
        let result = try await makeParser().parse(url: url)
        XCTAssertEqual(result.format, "html")
        XCTAssertEqual(result.document.title, "HTML документ")
        let text = allText(result.document)
        XCTAssertTrue(text.contains("Привет «мир»"))
        XCTAssertFalse(text.contains("alert"))
        XCTAssertFalse(text.contains("color: red"))
        XCTAssertEqual(result.stats.tableCount, 1)
        XCTAssertGreaterThanOrEqual(result.stats.listItemCount, 2)
        XCTAssertTrue(result.document.diagnostics.contains { $0.code == "md_asset_missing" })
        let blocks = allBlocks(result.document)
        XCTAssertTrue(blocks.contains { block in
            if case .paragraph(let spans) = block {
                return spans.contains { $0.text.contains("жирно") && $0.bold == true }
                    && spans.contains { $0.text.contains("ссылка") && $0.link == "https://example.com" }
                    && spans.contains { $0.text == "н" && $0.baseline == -1 }
            }
            return false
        })
    }

    // MARK: - RTF

    func testRTFParsesCyrillicStylesTablesFieldsAndFootnotes() async throws {
        let writer = try FixtureWriter()
        // "Привет" in cp1251 hex escapes: CF F0 E8 E2 E5 F2
        let rtf = "{\\rtf1\\ansi\\ansicpg1251\\deff0{\\fonttbl{\\f0 Times New Roman;}}\\f0\\fs24 {\\b\\'cf\\'f0\\'e8\\'e2\\'e5\\'f2} \\i world\\par {\\field{\\*\\fldinst{HYPERLINK \"https://example.com\"}}{\\fldrslt link}}\\par \\trowd\\cellx3000\\cellx6000 A\\cell B\\cell\\row \\trowd\\cellx3000\\cellx6000 1\\cell 2\\cell\\row \\pard {\\footnote note}{\\pict 0000}\\par}"
        let url = try writer.write(rtf, name: "doc.rtf", encoding: .isoLatin1)
        let result = try await makeParser().parse(url: url)
        XCTAssertEqual(result.format, "rtf")
        let text = allText(result.document)
        XCTAssertTrue(text.contains("Привет"), "RTF text was: \(text)")
        XCTAssertTrue(text.contains("world"))
        XCTAssertTrue(text.contains("link"))
        XCTAssertEqual(result.stats.tableCount, 1)
        XCTAssertTrue(allBlocks(result.document).contains { block in
            if case .paragraph(let spans) = block {
                return spans.contains { $0.text.contains("Привет") && $0.bold == true }
            }
            return false
        })
        XCTAssertTrue(allBlocks(result.document).contains { block in
            if case .paragraph(let spans) = block {
                return spans.contains { $0.link == "https://example.com" && $0.text.contains("link") }
            }
            return false
        })
        XCTAssertTrue(result.diagnostics.contains { $0.code == "unsupported_object" })
        XCTAssertFalse(result.document.footnotes.isEmpty)
        XCTAssertTrue(text.contains("[изображение]"))
    }

    // MARK: - FB2

    func testFB2ParsesSectionsNotesAndBinaryImages() async throws {
        let writer = try FixtureWriter()
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZQmcAAAAASUVORK5CYII="
        let fb2 = """
        <?xml version="1.0" encoding="windows-1251"?>
        <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
        <description><title-info><book-title>Книга</book-title><author><first-name>Иван</first-name><last-name>Петров</last-name></author><annotation><p>Аннотация</p></annotation></title-info></description>
        <body>
        <title><p>Книга</p></title>
        <section><title><p>Глава 1</p></title><p>Текст <emphasis>курсив</emphasis> и <strong>жирный</strong><a l:href="#n1" type="note">[1]</a>.</p>
        <image l:href="#cover.png" alt="обложка"/>
        <table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>
        <section><title><p>Подглава</p></title><p>Вложенный текст.</p></section>
        </section>
        </body>
        <body name="notes"><section id="n1"><title><p>1</p></title><p>Текст сноски.</p></section></body>
        <binary id="cover.png" content-type="image/png">\(pngBase64)</binary>
        </FictionBook>
        """
        let url = try writer.write(fb2, name: "book.fb2", encoding: FormatText.windows1251)
        let result = try await makeParser().parse(url: url)
        XCTAssertEqual(result.format, "fb2")
        XCTAssertEqual(result.document.title, "Книга")
        let text = allText(result.document)
        XCTAssertTrue(text.contains("Глава 1"))
        XCTAssertTrue(text.contains("Вложенный текст"))
        XCTAssertEqual(result.stats.imageCount, 1)
        XCTAssertEqual(result.stats.tableCount, 1)
        XCTAssertFalse(result.document.footnotes.isEmpty)
        XCTAssertFalse(result.assetData.isEmpty)

        // .fb2.zip should detect and parse too.
        let zipped = try writer.write(TestZipBuilder.build([.init(path: "book.fb2", data: Data(fb2.data(using: FormatText.windows1251)!), compress: false)]), name: "book.fb2.zip")
        let zipResult = try await makeParser().parse(url: zipped)
        XCTAssertEqual(zipResult.format, "fb2")
        XCTAssertEqual(zipResult.document.title, "Книга")
    }

    // MARK: - ODT

    private func makeODT(content: String, styles: String = "", meta: String = "", extra: [TestZipBuilder.Entry] = []) -> Data {
        var entries: [TestZipBuilder.Entry] = [
            .init(path: "mimetype", data: Data("application/vnd.oasis.opendocument.text".utf8), compress: false),
            .init(path: "content.xml", data: Data(content.utf8), compress: false),
            .init(path: "META-INF/manifest.xml", data: Data("<?xml version=\"1.0\"?><manifest:manifest xmlns:manifest=\"urn:oasis:names:tc:opendocument:xmlns:manifest:1.0\"><manifest:file-entry manifest:full-path=\"/\" manifest:media-type=\"application/vnd.oasis.opendocument.text\"/></manifest:manifest>".utf8), compress: false)
        ]
        if !styles.isEmpty {
            entries.append(.init(path: "styles.xml", data: Data(styles.utf8), compress: false))
        }
        if !meta.isEmpty {
            entries.append(.init(path: "meta.xml", data: Data(meta.utf8), compress: false))
        }
        entries.append(contentsOf: extra)
        return TestZipBuilder.build(entries)
    }

    func testODTParsesHeadingsListsTablesFootnotesImagesAndMath() async throws {
        let writer = try FixtureWriter()
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZQmcAAAAASUVORK5CYII="
        let png = Data(base64Encoded: pngBase64)!
        let content = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:xlink="http://www.w3.org/1999/xlink" xmlns:math="http://www.w3.org/1998/Math/MathML" office:version="1.2">
        <office:automatic-styles>
          <text:list-style style:name="L1"><text:list-level-style-number text:level="1"/></text:list-style>
        </office:automatic-styles>
        <office:body><office:text>
          <text:h text:outline-level="1">Вопрос 1. ODT</text:h>
          <text:p>Обычный <text:span text:style-name="T1">жирный</text:span> текст<text:note text:id="n1"><text:note-body><text:p>Сноска ODT</text:p></text:note-body></text:note>.</text:p>
          <text:list text:style-name="L1"><text:list-item><text:p>Первый</text:p></text:list-item><text:list-item><text:p>Второй</text:p></text:list-item></text:list>
          <table:table>
            <table:table-header-rows><table:table-row><table:table-cell><text:p>A</text:p></table:table-cell><table:table-cell><text:p>B</text:p></table:table-cell></table:table-row></table:table-header-rows>
            <table:table-row><table:table-cell table:number-columns-spanned="2"><text:p>Объединённая</text:p></table:table-cell><table:covered-table-cell/></table:table-row>
          </table:table>
          <text:p><draw:frame draw:name="схема"><draw:image xlink:href="Pictures/img.png"/></draw:frame></text:p>
          <text:p><math:math><math:mrow><math:mi>x</math:mi><math:mo>+</math:mo><math:mn>1</math:mn></math:mrow></math:math></text:p>
        </office:text></office:body>
        </office:document-content>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0">
        <office:styles><style:style style:name="T1" style:family="text"><style:text-properties fo:font-weight="bold"/></style:style></office:styles>
        </office:document-styles>
        """
        let meta = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-meta xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:meta="urn:oasis:names:tc:opendocument:xmlns:meta:1.0"><office:meta><dc:title>ODT документ</dc:title><dc:creator>Автор</dc:creator><meta:creation-date>2026-01-02T03:04:05</meta:creation-date></office:meta></office:document-meta>
        """
        let data = makeODT(content: content, styles: styles, meta: meta, extra: [.init(path: "Pictures/img.png", data: png, compress: false)])
        let url = try writer.write(data, name: "doc.odt")
        let result = try await makeParser().parse(url: url)
        XCTAssertEqual(result.format, "odt")
        XCTAssertEqual(result.document.title, "ODT документ")
        let text = allText(result.document)
        XCTAssertTrue(text.contains("жирный"))
        XCTAssertEqual(result.stats.topicCount, 1)
        XCTAssertEqual(result.stats.tableCount, 1)
        XCTAssertGreaterThanOrEqual(result.stats.listItemCount, 2)
        XCTAssertEqual(result.stats.imageCount, 1)
        XCTAssertFalse(result.assetData.isEmpty)
        XCTAssertFalse(result.document.footnotes.isEmpty)
        XCTAssertTrue(result.diagnostics.contains { $0.code == "formula_fallback" })
        let blocks = allBlocks(result.document)
        let table = blocks.compactMap { block -> TableBlock? in
            if case .table(let t) = block { return t }
            return nil
        }.first
        XCTAssertEqual(table?.header?.cells.count, 2)
        XCTAssertEqual(table?.rows.first?.cells.first?.colSpan, 2)
        XCTAssertTrue(blocks.contains { block in
            if case .paragraph(let spans) = block {
                return spans.contains { $0.text == "жирный" && $0.bold == true }
            }
            return false
        })
        XCTAssertTrue(blocks.contains { block in
            if case .equation(let text, _, _) = block { return text.contains("x") && text.contains("+") }
            return false
        })
    }

    func testODTRejectsMacrosAndWrongMimetype() async throws {
        let writer = try FixtureWriter()
        let content = "<office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\"><office:body><office:text><text:p>hi</text:p></office:text></office:body></office:document-content>"
        let macro = makeODT(content: content, extra: [.init(path: "Basic/scripts.xml", data: Data("<x/>".utf8), compress: false)])
        let macroURL = try writer.write(macro, name: "macro.odt")
        do {
            _ = try await makeParser().parse(url: macroURL)
            XCTFail("Expected macroEnabled")
        } catch let error as ParserError {
            XCTAssertEqual(error, .macroEnabled)
        }
        let wrongMime = TestZipBuilder.build([
            .init(path: "mimetype", data: Data("application/vnd.oasis.opendocument.spreadsheet".utf8), compress: false),
            .init(path: "content.xml", data: Data(content.utf8), compress: false)
        ])
        let wrongURL = try writer.write(wrongMime, name: "sheet.odt")
        do {
            _ = try await makeParser().parse(url: wrongURL)
            XCTFail("Expected unsupportedFormat")
        } catch let error as ParserError {
            if case .unsupportedFormat = error {} else { XCTFail("wrong error \(error)") }
        }
    }

    // MARK: - EPUB

    func testEPUBParsesSpineMetadataChaptersImagesAndDRMRejection() async throws {
        let writer = try FixtureWriter()
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZQmcAAAAASUVORK5CYII=")!
        let epub = TestZipBuilder.build([
            .init(path: "mimetype", data: Data("application/epub+zip".utf8), compress: false),
            .init(path: "META-INF/container.xml", data: Data("<?xml version=\"1.0\"?><container><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>".utf8), compress: false),
            .init(path: "OEBPS/content.opf", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>EPUB книга</dc:title><dc:creator>Автор</dc:creator><dc:language>ru</dc:language></metadata>
            <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/><item id="img" href="pic.png" media-type="image/png"/></manifest>
            <spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>
            """.utf8), compress: false),
            .init(path: "OEBPS/nav.xhtml", data: Data("<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body><nav><ol><li><a href=\"ch1.xhtml\">Глава 1</a></li><li><a href=\"ch2.xhtml\">Глава 2</a></li></ol></nav></body></html>".utf8), compress: false),
            .init(path: "OEBPS/ch1.xhtml", data: Data("<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><title>First</title></head><body><section epub:type=\"chapter\"><h1>Глава 1</h1><p>Текст главы <b>один</b>.</p><p>Сноска<a epub:type=\"noteref\" href=\"#fn1\">1</a></p><aside id=\"fn1\" epub:type=\"footnote\"><p>Сноска EPUB</p></aside><img src=\"pic.png\" alt=\"рисунок\"/></section></body></html>".utf8), compress: false),
            .init(path: "OEBPS/ch2.xhtml", data: Data("<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Глава без заголовка.</p></body></html>".utf8), compress: false),
            .init(path: "OEBPS/pic.png", data: png, compress: false)
        ])
        let url = try writer.write(epub, name: "book.epub")
        let result = try await makeParser().parse(url: url)
        XCTAssertEqual(result.format, "epub")
        XCTAssertEqual(result.document.title, "EPUB книга")
        let text = allText(result.document)
        XCTAssertTrue(text.contains("Глава 1"))
        XCTAssertTrue(text.contains("Текст главы один"))
        XCTAssertTrue(text.contains("Глава без заголовка"))
        XCTAssertEqual(result.stats.topicCount, 2)
        XCTAssertGreaterThanOrEqual(result.stats.imageCount, 1)
        XCTAssertFalse(result.document.footnotes.isEmpty)
        XCTAssertFalse(result.assetData.isEmpty)

        let drm = TestZipBuilder.build([
            .init(path: "mimetype", data: Data("application/epub+zip".utf8), compress: false),
            .init(path: "META-INF/container.xml", data: Data("<container/>".utf8), compress: false),
            .init(path: "META-INF/encryption.xml", data: Data("<encryption/>".utf8), compress: false)
        ])
        let drmURL = try writer.write(drm, name: "drm.epub")
        do {
            _ = try await makeParser().parse(url: drmURL)
            XCTFail("Expected epubDRMProtected")
        } catch let error as ParserError {
            XCTAssertEqual(error, .epubDRMProtected)
        }
        let notEpub = try writer.write(TestZipBuilder.build([.init(path: "hello.txt", data: Data("hi".utf8), compress: false)]), name: "fake.epub")
        do {
            _ = try await makeParser().parse(url: notEpub)
            XCTFail("Expected failure")
        } catch let error as ParserError {
            switch error {
            case .notEPUB, .corruptedContainer: break
            case .unsupportedFormat: break
            default: XCTFail("wrong error \(error)")
            }
        }
    }

    // MARK: - TeX

    func testTeXParsesSectionsListsTableCodeMathLinksAndMacros() async throws {
        let writer = try FixtureWriter()
        let tex = #"""
        \documentclass{article}
        \title{Конспект TeX}
        \author{Студент}
        \newcommand{\term}[1]{\textbf{#1}}
        \begin{document}
        \section{Вопрос 1. Механика}
        \subsection{Законы}
        Текст с \term{термином}, \emph{курсивом} и ссылкой \href{https://example.com}{сайт}.
        \begin{itemize}
        \item Первый пункт
        \item Второй пункт
        \end{itemize}
        \begin{enumerate}
        \item Нумерованный
        \end{enumerate}
        \begin{tabular}{|l|r|}
        \hline
        A & B \\
        \hline
        1 & 2 \\
        \hline
        \end{tabular}
        \begin{verbatim}
        func main() {}
        \end{verbatim}
        \[
        E = mc^2
        \]
        \begin{equation}
        a^2 + b^2 = c^2
        \end{equation}
        \footnote{Сноска TeX}
        \end{document}
        """#
        let url = try writer.write(tex, name: "notes.tex")
        let result = try await makeParser().parse(url: url)
        XCTAssertEqual(result.format, "tex")
        XCTAssertEqual(result.document.title, "Конспект TeX")
        let text = allText(result.document)
        XCTAssertTrue(text.contains("Вопрос 1. Механика"))
        XCTAssertTrue(text.contains("термином"))
        XCTAssertEqual(result.stats.tableCount, 1)
        XCTAssertGreaterThanOrEqual(result.stats.listItemCount, 3)
        XCTAssertGreaterThanOrEqual(result.stats.codeBlockCount, 1)
        XCTAssertFalse(result.document.footnotes.isEmpty)
        let blocks = allBlocks(result.document)
        XCTAssertTrue(blocks.contains { block in
            if case .paragraph(let spans) = block {
                return spans.contains { $0.text.contains("термином") && $0.bold == true }
                    && spans.contains { $0.link == "https://example.com" }
            }
            return false
        })
        XCTAssertTrue(blocks.contains { block in
            if case .equation(_, let latex, _) = block { return (latex ?? "").contains("E = mc") || (latex ?? "").contains("E=mc") || (latex ?? "").contains("E = mc^2") || (latex ?? "").contains("c^2") }
            return false
        })
    }

    func testTeXZIncludesAndPathSafety() async throws {
        let writer = try FixtureWriter()
        let zip = TestZipBuilder.build([
            .init(path: "main.tex", data: Data("""
            \\documentclass{article}
            \\begin{document}
            \\section{Главная}
            \\input{chapters/part}
            \\includegraphics{images/pic.png}
            \\input{../secret}
            \\end{document}
            """.utf8), compress: false),
            .init(path: "chapters/part.tex", data: Data("Текст включения.".utf8), compress: false),
            .init(path: "images/pic.png", data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZQmcAAAAASUVORK5CYII=")!, compress: false)
        ])
        let url = try writer.write(zip, name: "project.texz")
        let result = try await makeParser().parse(url: url)
        XCTAssertEqual(result.format, "texz")
        let text = allText(result.document)
        XCTAssertTrue(text.contains("Текст включения"))
        XCTAssertEqual(result.stats.imageCount, 1)
        XCTAssertTrue(result.diagnostics.contains { $0.code == "tex_include_unsupported" })
    }

    func testTeXRejectsUnsupportedEncodingAndIncludeCycleIsSafe() async throws {
        let writer = try FixtureWriter()
        let legacy = try writer.write(Data("\\section{Привет}".data(using: FormatText.windows1251)!), name: "bad.tex")
        do {
            _ = try await makeParser().parse(url: legacy)
            XCTFail("Expected encodingUnsupported")
        } catch let error as ParserError {
            XCTAssertEqual(error, .encodingUnsupported)
        }
        let cyclic = TestZipBuilder.build([
            .init(path: "main.tex", data: Data("\\begin{document}\\input{a}\\end{document}".utf8), compress: false),
            .init(path: "a.tex", data: Data("A\\input{b}".utf8), compress: false),
            .init(path: "b.tex", data: Data("B\\input{a}".utf8), compress: false)
        ])
        let cyclicURL = try writer.write(cyclic, name: "cycle.texz")
        let result = try await makeParser().parse(url: cyclicURL)
        XCTAssertTrue(allText(result.document).contains("A"))
        XCTAssertTrue(result.diagnostics.contains { $0.code == "tex_include_cycle" })
    }

    // MARK: - PDF / OCR

    func testPDFTextLayerParsing() async throws {
        let writer = try FixtureWriter()
        let url = try writer.write(PDFFixture.makePDF(text: "Lecture PDF text layer"), name: "lecture.pdf")
        let parser = makeParser()
        let result = try await parser.parse(url: url)
        XCTAssertEqual(result.format, "pdf")
        let text = allText(result.document)
        XCTAssertTrue(text.contains("Lecture PDF text layer"), "PDF text was: \(text)")
        XCTAssertEqual(result.parserVersion, "pdf-\(ParserInfo.version)")
    }

    func testPDFScannedPageUsesMockOCRAndReportsUnavailable() async throws {
        let writer = try FixtureWriter()
        let url = try writer.write(PDFFixture.makePDF(text: nil), name: "scan.pdf")
        let mock = MockOCREngine(text: "Распознанный текст страницы", confidence: 0.9)
        let parser = makeParser(ocr: mock)
        let result = try await parser.parse(url: url)
        XCTAssertEqual(mock.callCount, 1)
        XCTAssertTrue(allText(result.document).contains("Распознанный текст"))
        let noOCR = DocumentImportOptions()
        var options2 = noOCR
        options2.enableOCR = false
        do {
            _ = try await parser.parse(url: url, options: options2)
            XCTFail("Expected pdfNoTextLayer")
        } catch let error as ParserError {
            XCTAssertEqual(error, .pdfNoTextLayer)
        }
    }

    func testPDFErrorsForCorruptedAndWrongPasswordPolicy() async throws {
        let writer = try FixtureWriter()
        let corrupted = try writer.write(Data("%PDF-1.4\nnot really a pdf\n".utf8), name: "broken.pdf")
        do {
            _ = try await makeParser().parse(url: corrupted)
            XCTFail("Expected pdfCorrupted")
        } catch let error as ParserError {
            XCTAssertEqual(error, .pdfCorrupted)
        }
    }

    // MARK: - Images

    func testImageOCRImportAndErrorCases() async throws {
        let writer = try FixtureWriter()
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZQmcAAAAASUVORK5CYII=")!
        let url = try writer.write(png, name: "photo.png")
        let mock = MockOCREngine(text: "Вопрос 1. Скан\nТекст со скана", confidence: 0.92)
        let parser = makeParser(ocr: mock)
        let result = try await parser.parse(url: url)
        XCTAssertEqual(result.format, "image")
        XCTAssertEqual(result.parserVersion, "ocr-\(ParserInfo.version)")
        XCTAssertTrue(allText(result.document).contains("Текст со скана"))
        XCTAssertEqual(mock.callCount, 1)

        var options = DocumentImportOptions()
        options.enableOCR = false
        do {
            _ = try await parser.parse(url: url, options: options)
            XCTFail("Expected ocrRequired")
        } catch let error as ParserError {
            XCTAssertEqual(error, .ocrRequired)
        }
        let failingParser = makeParser(ocr: MockOCREngine(text: "", confidence: 0.0))
        do {
            _ = try await failingParser.parse(url: url)
            XCTFail("Expected ocrFailed")
        } catch let error as ParserError {
            XCTAssertEqual(error, .ocrFailed)
        }
    }

    // MARK: - DOC

    func testDOCParsesWord97PieceTable() async throws {
        let writer = try FixtureWriter()
        let text = "Вопрос 1. Word 97\rПривет из документа .doc.\r"
        let url = try writer.write(DOCFixture.makeDOC(text: text), name: "legacy.doc")
        let result = try await makeParser().parse(url: url)
        XCTAssertEqual(result.format, "doc")
        XCTAssertEqual(result.parserVersion, "doc-\(ParserInfo.version)")
        let rendered = allText(result.document)
        XCTAssertTrue(rendered.contains("Привет из документа .doc"), "DOC text was: \(rendered)")
        XCTAssertEqual(result.document.topics.first?.title, "Вопрос 1. Word 97")
    }

    // MARK: - Security limits

    func testRejectsZipSlipAndDTDAndLimits() async throws {
        let writer = try FixtureWriter()
        let slip = TestZipBuilder.build([.init(path: "../escape.txt", data: Data("x".utf8), compress: false)])
        let slipURL = try writer.write(slip, name: "slip.fb2.zip")
        do {
            _ = try await makeParser().parse(url: slipURL)
            XCTFail("Expected rejection")
        } catch let error as ParserError {
            XCTAssertTrue(error == .limitExceeded("недопустимый путь внутри ZIP") || error == .limitExceeded("размер записи ZIP") || error == .corruptedContainer)
        }

        let dtd = try writer.write(Data("<?xml version=\"1.0\"?><!DOCTYPE x [<!ENTITY a \"b\">]><html><body>hi</body></html>".utf8), name: "entity.html")
        do {
            _ = try await makeParser().parse(url: dtd)
        } catch let error as ParserError {
            // HTML tokenizer is not an XML parser; either safely renders without entity expansion or rejects.
            XCTAssertTrue(error == .xmlMalformed("html: ENTITY запрещены") || error.code == "xml_malformed")
        }

        let bigText = try writer.write(String(repeating: "a", count: 2_000), name: "big.txt")
        var limitOptions = DocumentImportOptions()
        limitOptions.maxCharacters = 100
        do {
            _ = try await makeParser().parse(url: bigText, options: limitOptions)
            XCTFail("Expected limitExceeded")
        } catch let error as ParserError {
            if case .limitExceeded = error {} else { XCTFail("wrong error \(error)") }
        }
    }
}
