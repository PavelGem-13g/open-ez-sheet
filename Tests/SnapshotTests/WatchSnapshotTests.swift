import XCTest
import SwiftUI
import UIKit
import EZSheetCore

@MainActor
final class WatchSnapshotTests: XCTestCase {
    private struct Device {
        let name: String
        let size: CGSize
    }

    private static let devices: [Device] = [
        Device(name: "40mm", size: CGSize(width: 162, height: 197)),
        Device(name: "41mm", size: CGSize(width: 176, height: 215)),
        Device(name: "45mm", size: CGSize(width: 198, height: 242)),
        Device(name: "49mm", size: CGSize(width: 205, height: 251))
    ]

    private static let referenceDirectory: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ReferenceSnapshots", isDirectory: true)
    }()

    private var isRecording: Bool {
        if ProcessInfo.processInfo.environment["EZSHEET_RECORD_SNAPSHOTS"] == "1" { return true }
        let marker = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent(".record-snapshots")
        return FileManager.default.fileExists(atPath: marker.path)
    }

    // MARK: - Tests

    func testReaderLayoutsForAllWatchSizesLightTheme() throws {
        let topic = Self.readerTopic()
        for device in Self.devices {
            let rendered = try renderReader(device: device, topic: topic, settings: ReadingSettings(), scheme: .light)
            XCTAssertEqual(rendered.image.size.width * rendered.image.scale, device.size.width * 2, accuracy: 0.5)
            XCTAssertEqual(rendered.image.size.height * rendered.image.scale, device.size.height * 2, accuracy: 0.5)
            try verifySnapshot(name: "reader_\(device.name)_light", rendered: rendered)
        }
    }

    func testReaderDarkThemeAndOpacitySnapshots() throws {
        let device = Device(name: "45mm", size: CGSize(width: 198, height: 242))
        let topic = Self.readerTopic()
        let defaultSettings = ReadingSettings()
        let light = try renderReader(device: device, topic: topic, settings: defaultSettings, scheme: .light)
        let dark = try renderReader(device: device, topic: topic, settings: defaultSettings, scheme: .dark)
        let lowOpacitySettings = ReadingSettings(fontSize: 14, opacity: 0.35, theme: .light)
        let lowOpacity = try renderReader(device: device, topic: topic, settings: lowOpacitySettings, scheme: .light)

        let lightStats = try Self.pixelStatistics(light.image)
        let darkStats = try Self.pixelStatistics(dark.image)
        XCTAssertGreaterThan(lightStats.averageLuminance, darkStats.averageLuminance + 80, "Dark theme must render a dark background")
        let opacityDiff = try Self.meanAbsoluteDifference(light.image, lowOpacity.image)
        XCTAssertGreaterThan(opacityDiff, 0.5, "Changing opacity must visibly affect the reader layout")

        try verifySnapshot(name: "reader_45mm_dark", rendered: dark)
        try verifySnapshot(name: "reader_45mm_opacity35", rendered: lowOpacity)
    }

    func testTableCardAndMatrixSnapshots() throws {
        let device = Device(name: "45mm", size: CGSize(width: 198, height: 242))
        let table = Self.sampleTable()
        let settings = ReadingSettings()

        let cardTopic = Topic(
            id: "table-topic",
            ordinal: 1,
            title: "Вопрос 03. Таблицы",
            sections: [
                SectionNode(id: "table-s1", level: 2, title: "Сравнение", blocks: [.table(table)], children: [])
            ]
        )
        let cards = try renderReader(device: device, topic: cardTopic, settings: settings, scheme: .light)
        try verifySnapshot(name: "table_cards_45mm_light", rendered: cards)

        let matrixContent = WatchTableBlockView(table: table, settings: settings, initialMatrixMode: true)
            .padding(4)
        let matrix = try render(matrixContent, size: device.size, scheme: .light)
        try verifySnapshot(name: "table_matrix_45mm_light", rendered: matrix)

        let cardDiff = try Self.meanAbsoluteDifference(cards.image, matrix.image)
        XCTAssertGreaterThan(cardDiff, 0.2, "Card and matrix table layouts must differ")
    }

    func testCodeBlockSnapshotPreservesIndentationAndLongLines() throws {
        let device = Device(name: "45mm", size: CGSize(width: 198, height: 242))
        let codeTopic = Topic(
            id: "code-topic",
            ordinal: 1,
            title: "Вопрос 04. Пример кода",
            sections: [
                SectionNode(
                    id: "code-s1",
                    level: 2,
                    title: "Пример на C++",
                    blocks: [.code(text: Self.longCode, language: "cpp")],
                    children: []
                )
            ]
        )
        let rendered = try renderReader(device: device, topic: codeTopic, settings: ReadingSettings(), scheme: .light)
        try verifySnapshot(name: "code_45mm_light", rendered: rendered)
    }

    // MARK: - Rendering

    private func renderReader(device: Device, topic: Topic, settings: ReadingSettings, scheme: ColorScheme) throws -> Rendered {
        let content = WatchReaderContent(
            topic: topic,
            subjectId: "snapshot-subject",
            selectedSection: topic.sections.first,
            settings: settings,
            isBookmarked: false,
            onToggleBookmark: {},
            onSelectSection: { _ in }
        )
        return try render(content, size: device.size, scheme: scheme)
    }

    private func render<V: View>(_ content: V, size: CGSize, scheme: ColorScheme) throws -> Rendered {
        let canvas = ZStack(alignment: .topLeading) {
            (scheme == .dark ? Color.black : Color.white)
            content
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .environment(\.colorScheme, scheme)

        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        guard let image = renderer.uiImage, let data = image.pngData() else {
            throw SnapshotError.renderFailed
        }
        return Rendered(image: image, pngData: data)
    }

    // MARK: - Snapshot comparison

    private struct Rendered {
        let image: UIImage
        let pngData: Data
    }

    private enum SnapshotError: Error, CustomStringConvertible {
        case renderFailed
        case missingReference(URL)
        case unreadableImage(URL)

        var description: String {
            switch self {
            case .renderFailed: return "ImageRenderer did not produce an image"
            case .missingReference(let url): return "Missing reference snapshot: \(url.path). Run tests with EZSHEET_RECORD_SNAPSHOTS=1."
            case .unreadableImage(let url): return "Could not decode image at \(url.path)"
            }
        }
    }

    private func verifySnapshot(name: String, rendered: Rendered) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.referenceDirectory, withIntermediateDirectories: true)
        let url = Self.referenceDirectory.appendingPathComponent("\(name).png")
        if isRecording {
            try rendered.pngData.write(to: url)
            return
        }
        guard fm.fileExists(atPath: url.path) else {
            throw SnapshotError.missingReference(url)
        }
        guard let reference = UIImage(contentsOfFile: url.path) else {
            throw SnapshotError.unreadableImage(url)
        }
        let referenceStats = try Self.pixelStatistics(reference)
        let renderedStats = try Self.pixelStatistics(rendered.image)
        XCTAssertEqual(referenceStats.width, renderedStats.width, "Snapshot width changed for \(name)")
        XCTAssertEqual(referenceStats.height, renderedStats.height, "Snapshot height changed for \(name)")
        guard referenceStats.width == renderedStats.width, referenceStats.height == renderedStats.height else { return }

        let meanDiff = try Self.meanAbsoluteDifference(reference, rendered.image)
        XCTAssertLessThanOrEqual(meanDiff, 1.5, "Snapshot \(name) differs from its reference (mean diff \(meanDiff))")
    }

    private struct PixelStatistics {
        let width: Int
        let height: Int
        let bytes: [UInt8]
        let averageLuminance: Double
    }

    private static func rgbaBytes(_ image: UIImage) throws -> PixelStatistics {
        guard let cgImage = image.cgImage else { throw SnapshotError.renderFailed }
        let width = cgImage.width
        let height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw SnapshotError.renderFailed
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var lumaTotal: Double = 0
        let pixelCount = width * height
        for index in stride(from: 0, to: bytes.count, by: 4) {
            let r = Double(bytes[index]) / 255.0
            let g = Double(bytes[index + 1]) / 255.0
            let b = Double(bytes[index + 2]) / 255.0
            lumaTotal += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        let average = pixelCount > 0 ? lumaTotal / Double(pixelCount) * 255.0 : 0
        return PixelStatistics(width: width, height: height, bytes: bytes, averageLuminance: average)
    }

    private static func pixelStatistics(_ image: UIImage) throws -> PixelStatistics {
        try rgbaBytes(image)
    }

    private static func meanAbsoluteDifference(_ lhs: UIImage, _ rhs: UIImage) throws -> Double {
        let a = try rgbaBytes(lhs)
        let b = try rgbaBytes(rhs)
        guard a.width == b.width, a.height == b.height, a.bytes.count == b.bytes.count else {
            return 255
        }
        guard !a.bytes.isEmpty else { return 0 }
        var total: Double = 0
        for i in a.bytes.indices {
            total += abs(Double(a.bytes[i]) - Double(b.bytes[i]))
        }
        return total / Double(a.bytes.count)
    }

    // MARK: - Fixtures

    private static func readerTopic() -> Topic {
        let section1 = SectionNode(
            id: "s1",
            level: 2,
            title: "Краткий ответ",
            blocks: [
                .paragraph([
                    InlineSpan(text: "Указатель хранит "),
                    InlineSpan(text: "адрес объекта", bold: true),
                    InlineSpan(text: " в памяти: "),
                    InlineSpan(text: "int* p = &x;", code: true),
                    InlineSpan(text: ".")
                ]),
                .list(ListBlock(items: [
                    ListItem(level: 0, marker: "•", spans: [InlineSpan(text: "Разыменование: "), InlineSpan(text: "*p", code: true)]),
                    ListItem(level: 1, marker: "◦", spans: [InlineSpan(text: "Проверяйте указатель перед доступом.")])
                ]))
            ],
            children: [
                SectionNode(
                    id: "s1-h3",
                    level: 3,
                    title: "Важно",
                    blocks: [.paragraph([InlineSpan(text: "Нулевой указатель нельзя разыменовывать.")])],
                    children: []
                )
            ]
        )
        let sections = [section1] + (2...6).map { index in
            SectionNode(
                id: "s\(index)",
                level: 2,
                title: "Раздел \(index)",
                blocks: [.paragraph([InlineSpan(text: "Содержимое раздела \(index).")])],
                children: []
            )
        }
        return Topic(
            id: "snapshot-topic",
            ordinal: 1,
            title: "Вопрос 01. Указатели и ссылки",
            metadata: "Лекции: 01",
            sections: sections,
            isManual: false
        )
    }

    private static func sampleTable() -> TableBlock {
        TableBlock(
            header: TableRow(cells: [
                TableCell(spans: [InlineSpan(text: "Поле")]),
                TableCell(spans: [InlineSpan(text: "Значение")]),
                TableCell(spans: [InlineSpan(text: "Комментарий")])
            ]),
            rows: [
                TableRow(cells: [
                    TableCell(spans: [InlineSpan(text: "Тип")]),
                    TableCell(spans: [InlineSpan(text: "int*")]),
                    TableCell(spans: [InlineSpan(text: "Указатель на int")])
                ]),
                TableRow(cells: [
                    TableCell(spans: [InlineSpan(text: "Адрес")]),
                    TableCell(spans: [InlineSpan(text: "0x7FFE")]),
                    TableCell(spans: [InlineSpan(text: "Локальная переменная")])
                ])
            ],
            columnCount: 3
        )
    }

    private static let longCode = """
    #include <iostream>

    int main() {
        int value = 42;
        int* pointer = &value;
        std::cout << "value = " << *pointer << std::endl;
        return 0;
    }
    """
}
