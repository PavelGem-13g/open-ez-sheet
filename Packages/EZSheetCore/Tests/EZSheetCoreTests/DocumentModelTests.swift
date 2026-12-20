import XCTest
@testable import EZSheetCore

final class DocumentModelTests: XCTestCase {
    func testBlockRoundTrip() throws {
        let topic = Topic(
            id: "t1",
            ordinal: 1,
            title: "Вопрос 01. Тест",
            metadata: "Лекции: 01",
            sections: [
                SectionNode(
                    id: "s1",
                    level: 2,
                    title: "Краткий ответ",
                    blocks: [
                        .paragraph([InlineSpan(text: "Текст "), InlineSpan(text: "std::vector", code: true), InlineSpan(text: " и ", bold: true)]),
                        .list(ListBlock(items: [ListItem(level: 0, marker: "•", spans: [InlineSpan(text: "пункт")])])),
                        .code(text: "int main() {\n    return 0;\n}", language: "cpp"),
                        .table(TableBlock(
                            header: TableRow(cells: [TableCell(spans: [InlineSpan(text: "A")]), TableCell(spans: [InlineSpan(text: "B")])]),
                            rows: [TableRow(cells: [TableCell(spans: [InlineSpan(text: "1")]), TableCell(spans: [InlineSpan(text: "2")])])],
                            columnCount: 2
                        )),
                        .image(assetId: "a1", alt: "Схема", width: 10, height: 20),
                        .equation(text: "a + b = c", latex: "a+b=c"),
                        .unsupported(kind: "chart", altText: "График", diagnosticId: "d1")
                    ]
                )
            ]
        )
        let doc = NormalizedDocument(title: "Тест", topics: [topic])
        let data = try CanonicalJSON.encode(doc)
        let decoded = try CanonicalJSON.decode(NormalizedDocument.self, from: data)
        XCTAssertEqual(decoded, doc)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"type\":\"paragraph\""))
        XCTAssertTrue(json.contains("\"type\":\"table\""))
        XCTAssertTrue(json.contains("\"schemaVersion\":1"))
    }

    func testSearchNormalization() {
        XCTAssertEqual("Ёжик".normalizedForSearch(), "ежик")
        XCTAssertEqual("ПРИВЕТ".normalizedForSearch(), "привет")
    }

    func testSpansMerge() {
        let spans: [InlineSpan] = [InlineSpan(text: "a", bold: true), InlineSpan(text: "b", bold: true), InlineSpan(text: "c")]
        let merged = spans.merged()
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].text, "ab")
    }

    func testTopicPlainText() {
        let topic = Topic(
            id: "t",
            ordinal: 1,
            title: "Вопрос 1. Указатели",
            sections: [
                SectionNode(id: "s", level: 2, title: "Ответ", blocks: [
                    .paragraph([InlineSpan(text: "unique_ptr")]),
                    .code(text: "int x = 1;")
                ])
            ]
        )
        XCTAssertTrue(topic.searchText.contains("unique_ptr"))
        XCTAssertTrue(topic.searchText.contains("int x = 1;"))
    }
}
