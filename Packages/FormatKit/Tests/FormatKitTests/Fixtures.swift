import Foundation
import CoreGraphics
import EZSheetCore
@testable import FormatKit

final class FixtureWriter {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("formatkit-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func write(_ data: Data, name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    func write(_ text: String, name: String, encoding: String.Encoding = .utf8) throws -> URL {
        try write(Data(text.data(using: encoding) ?? Data()), name: name)
    }
}

enum TestZipBuilder {
    struct Entry {
        let path: String
        let data: Data
        let compress: Bool
    }

    static func build(_ entries: [Entry]) -> Data {
        var local = Data()
        var central = Data()
        for entry in entries {
            let pathData = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let method: UInt16 = entry.compress ? 8 : 0
            let payload: Data
            if entry.compress {
                payload = deflateStored(entry.data)
            } else {
                payload = entry.data
            }
            let localOffset = UInt32(local.count)
            local.append(u32(0x04034B50))
            local.append(u16(20))
            local.append(u16(0))
            local.append(u16(method))
            local.append(u16(0))
            local.append(u16(0))
            local.append(u32(crc))
            local.append(u32(UInt32(payload.count)))
            local.append(u32(UInt32(entry.data.count)))
            local.append(u16(UInt16(pathData.count)))
            local.append(u16(0))
            local.append(pathData)
            local.append(payload)

            central.append(u32(0x02014B50))
            central.append(u16(20))
            central.append(u16(20))
            central.append(u16(0))
            central.append(u16(method))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u32(crc))
            central.append(u32(UInt32(payload.count)))
            central.append(u32(UInt32(entry.data.count)))
            central.append(u16(UInt16(pathData.count)))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u32(0))
            central.append(u32(localOffset))
            central.append(pathData)
        }
        var result = local
        let centralOffset = UInt32(result.count)
        result.append(central)
        result.append(u32(0x06054B50))
        result.append(u16(0))
        result.append(u16(0))
        result.append(u16(UInt16(entries.count)))
        result.append(u16(UInt16(entries.count)))
        result.append(u32(UInt32(central.count)))
        result.append(u32(centralOffset))
        result.append(u16(0))
        return result
    }

    // Store-only deflate blocks are valid DEFLATE streams and deterministic for tests.
    private static func deflateStored(_ data: Data) -> Data {
        var out = Data()
        var index = 0
        let maxBlock = 65_535
        repeat {
            let end = min(data.count, index + maxBlock)
            let chunk = data[index..<end]
            let isFinal: UInt8 = end == data.count ? 1 : 0
            out.append(isFinal)
            let len = UInt16(chunk.count)
            let nlen = ~len
            out.append(UInt8(len & 0xFF))
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(nlen & 0xFF))
            out.append(UInt8((nlen >> 8) & 0xFF))
            out.append(chunk)
            index = end
        } while index < data.count
        return out
    }

    static func crc32(_ data: Data) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1
            }
            table[i] = c
        }
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func u16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
    }

    private static func u32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }
}

final class MockOCREngine: OCREngine, @unchecked Sendable {
    private var calls = 0
    var result: Result<OCRPageResult, Error>

    init(text: String = "OCR текст", confidence: Float = 0.95) {
        self.result = .success(OCRPageResult(text: text, confidence: confidence))
    }

    init(error: Error) {
        self.result = .failure(error)
    }

    var callCount: Int { calls }

    func recognize(image: CGImage, languages: [String]) async throws -> OCRPageResult {
        calls += 1
        return try result.get()
    }
}

enum PDFFixture {
    static func makePDF(text: String?) -> Data {
        var objects: [Data] = []
        let contentStream: String
        if let text {
            let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
            contentStream = "BT /F1 16 Tf 72 720 Td (\(escaped)) Tj ET"
        } else {
            contentStream = ""
        }
        let contentData = Data(contentStream.utf8)
        let objectsData: [Data] = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>".utf8),
            Data("<< /Length \(contentData.count) >>\nstream\n".utf8) + contentData + Data("\nendstream".utf8),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8)
        ]
        objects = objectsData
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (i, obj) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(Data("\(i + 1) 0 obj\n".utf8))
            pdf.append(obj)
            pdf.append(Data("\nendobj\n".utf8))
        }
        let xrefOffset = pdf.count
        pdf.append(Data("xref\n0 \(objects.count + 1)\n".utf8))
        pdf.append(Data("0000000000 65535 f \n".utf8))
        for offset in offsets {
            let line = String(format: "%010d 00000 n \n", offset)
            pdf.append(Data(line.utf8))
        }
        pdf.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8))
        return pdf
    }
}

enum DOCFixture {
    static func makeDOC(text: String) -> Data {
        // Build WordDocument stream with a piece table and a compressed Windows-1251 piece.
        let cp1251 = FormatText.windows1251
        let encoded = text.data(using: cp1251) ?? Data(text.utf8)
        let textOffset = 0x400
        var wordDoc = Data(repeating: 0, count: 4096)
        func setU16(_ value: UInt16, at offset: Int) {
            wordDoc[offset] = UInt8(value & 0xFF)
            wordDoc[offset + 1] = UInt8((value >> 8) & 0xFF)
        }
        func setU32(_ value: UInt32, at offset: Int) {
            wordDoc[offset] = UInt8(value & 0xFF)
            wordDoc[offset + 1] = UInt8((value >> 8) & 0xFF)
            wordDoc[offset + 2] = UInt8((value >> 16) & 0xFF)
            wordDoc[offset + 3] = UInt8((value >> 24) & 0xFF)
        }
        setU16(0xA5EC, at: 0)
        setU16(0x00C1, at: 2)
        setU16(0x0419, at: 0x06)
        setU16(0x0200, at: 0x0A) // fWhichTblStm = 1Table
        setU32(UInt32(textOffset), at: 0x18)
        setU32(UInt32(textOffset + encoded.count), at: 0x1C)
        let clxOffset = 0
        let pieceCount = 1
        let lcb = (pieceCount + 1) * 4 + pieceCount * 8
        setU32(UInt32(clxOffset), at: 0x01A2)
        setU32(UInt32(5 + lcb), at: 0x01A6)
        wordDoc.replaceSubrange(textOffset..<(textOffset + encoded.count), with: encoded)

        var table = Data(repeating: 0, count: 4096)
        table[0] = 0x02
        func setTableU32(_ value: UInt32, at offset: Int) {
            table[offset] = UInt8(value & 0xFF)
            table[offset + 1] = UInt8((value >> 8) & 0xFF)
            table[offset + 2] = UInt8((value >> 16) & 0xFF)
            table[offset + 3] = UInt8((value >> 24) & 0xFF)
        }
        setTableU32(UInt32(lcb), at: 1)
        let plc = 5
        setTableU32(0, at: plc)
        setTableU32(UInt32(encoded.count), at: plc + 4)
        let pcd = plc + 8
        table[pcd] = 0
        table[pcd + 1] = 0
        let fcCompressed: UInt32 = 0x40000000 | (UInt32(textOffset) * 2)
        setTableU32(fcCompressed, at: pcd + 2)

        return buildCFB(wordDocument: wordDoc, table: table)
    }

    private static func buildCFB(wordDocument: Data, table: Data) -> Data {
        let sectorSize = 512
        let totalSectors = 1 + 8 + 8 + 1 // directory + word (8 sectors) + table (8 sectors) + FAT
        var data = Data(repeating: 0, count: 512 + totalSectors * sectorSize)
        func writeU16(_ value: UInt16, at offset: Int) {
            data[offset] = UInt8(value & 0xFF)
            data[offset + 1] = UInt8((value >> 8) & 0xFF)
        }
        func writeU32(_ value: UInt32, at offset: Int) {
            data[offset] = UInt8(value & 0xFF)
            data[offset + 1] = UInt8((value >> 8) & 0xFF)
            data[offset + 2] = UInt8((value >> 16) & 0xFF)
            data[offset + 3] = UInt8((value >> 24) & 0xFF)
        }
        func writeU64(_ value: UInt64, at offset: Int) {
            for i in 0..<8 { data[offset + i] = UInt8((value >> (UInt64(i) * 8)) & 0xFF) }
        }
        let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
        for (i, b) in signature.enumerated() { data[i] = b }
        writeU16(0x003E, at: 24)
        writeU16(3, at: 26)
        writeU16(0xFFFE, at: 28)
        writeU16(9, at: 30)
        writeU16(6, at: 32)
        writeU32(1, at: 44)
        writeU32(0, at: 48)
        writeU32(4096, at: 56)
        writeU32(0xFFFFFFFE, at: 60)
        writeU32(0, at: 64)
        writeU32(0xFFFFFFFE, at: 68)
        writeU32(0, at: 72)
        for i in 0..<109 { writeU32(0xFFFFFFFF, at: 76 + i * 4) }
        writeU32(UInt32(totalSectors - 1), at: 76) // DIFAT[0] = FAT sector

        // Directory sector 0
        let dirBase = 512
        func writeDirEntry(index: Int, name: String, type: UInt8, start: UInt32, size: UInt64) {
            let base = dirBase + index * 128
            var units = Array(name.utf16)
            units.append(0)
            let maxUnits = 31
            if units.count > maxUnits { units = Array(units.prefix(maxUnits)) }
            for (i, unit) in units.enumerated() {
                writeU16(unit, at: base + i * 2)
            }
            writeU16(UInt16(units.count * 2), at: base + 64)
            data[base + 66] = type
            data[base + 67] = 1
            writeU32(0xFFFFFFFF, at: base + 68)
            writeU32(0xFFFFFFFF, at: base + 72)
            writeU32(0xFFFFFFFF, at: base + 76)
            writeU32(start, at: base + 116)
            writeU64(size, at: base + 120)
        }
        writeDirEntry(index: 0, name: "Root Entry", type: 5, start: 0xFFFFFFFE, size: 0)
        writeU32(1, at: dirBase + 76)
        writeDirEntry(index: 1, name: "WordDocument", type: 2, start: 1, size: 4096)
        writeDirEntry(index: 2, name: "1Table", type: 2, start: 9, size: 4096)
        writeDirEntry(index: 3, name: "", type: 0, start: 0, size: 0)

        func sectorOffset(_ sector: Int) -> Int { 512 + sector * sectorSize }
        wordDocument.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = min(bytes.count, 4096)
            for i in 0..<count {
                data[sectorOffset(1) + i] = bytes[i]
            }
        }
        table.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = min(bytes.count, 4096)
            for i in 0..<count {
                data[sectorOffset(9) + i] = bytes[i]
            }
        }
        // FAT sector 17
        let fatBase = sectorOffset(17)
        for i in 0..<128 { writeU32(0xFFFFFFFF, at: fatBase + i * 4) }
        writeU32(0xFFFFFFFE, at: fatBase + 0 * 4) // directory
        for s in 1...8 {
            writeU32(s == 8 ? 0xFFFFFFFE : UInt32(s + 1), at: fatBase + s * 4)
        }
        for s in 9...16 {
            writeU32(s == 16 ? 0xFFFFFFFE : UInt32(s + 1), at: fatBase + s * 4)
        }
        writeU32(0xFFFFFFFD, at: fatBase + 17 * 4)
        return data
    }
}
