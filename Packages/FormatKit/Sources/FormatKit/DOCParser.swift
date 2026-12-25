import Foundation
import CoreFoundation
import EZSheetCore

private enum CFBError: Error {
    case corrupted
    case encrypted
    case macroEnabled
}

private struct CFBDirectoryEntry {
    let name: String
    let type: UInt8
    let startSector: UInt32
    let size: UInt64
}

private struct CFBReader {
    private var bytes: [UInt8] = []
    private var sectorSize: Int = 512
    private var miniSectorSize: Int = 64
    private var majorVersion: Int = 3
    private var fat: [UInt32] = []
    private var miniFAT: [UInt32] = []
    private var miniStream: [UInt8] = []
    var entries: [CFBDirectoryEntry] = []
    private var maxStreamSize: Int = 0

    static let endOfChain: UInt32 = 0xFFFFFFFE
    static let freeSector: UInt32 = 0xFFFFFFFF
    static let fatSector: UInt32 = 0xFFFFFFFD
    static let difatSector: UInt32 = 0xFFFFFFFC

    init(data: Data, maxStreamSize: Int) throws {
        guard data.count >= 512 else { throw CFBError.corrupted }
        let bytes = [UInt8](data)
        self.bytes = bytes
        self.maxStreamSize = maxStreamSize
        guard bytes[0] == 0xD0, bytes[1] == 0xCF, bytes[2] == 0x11, bytes[3] == 0xE0,
              bytes[4] == 0xA1, bytes[5] == 0xB1, bytes[6] == 0x1A, bytes[7] == 0xE1 else {
            throw CFBError.corrupted
        }
        func u16(_ offset: Int) -> UInt16 {
            guard offset + 2 <= bytes.count else { return 0 }
            return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            guard offset + 4 <= bytes.count else { return 0 }
            return UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
        }
        func u64(_ offset: Int) -> UInt64 {
            guard offset + 8 <= bytes.count else { return 0 }
            var value: UInt64 = 0
            for i in 0..<8 { value |= UInt64(bytes[offset + i]) << (UInt64(i) * 8) }
            return value
        }
        majorVersion = Int(u16(26))
        let sectorShift = Int(u16(30))
        let miniShift = Int(u16(32))
        guard (sectorShift == 9 || sectorShift == 12), (miniShift == 6) else { throw CFBError.corrupted }
        self.sectorSize = 1 << sectorShift
        self.miniSectorSize = 1 << miniShift
        let numFATSectors = Int(u32(44))
        let firstDirSector = u32(48)
        let miniCutoff = u32(56)
        let firstMiniFATSector = u32(60)
        let numMiniFATSectors = Int(u32(64))
        let firstDIFATSector = u32(68)
        let numDIFATSectors = Int(u32(72))
        guard numFATSectors >= 0, numFATSectors <= 65_536,
              numMiniFATSectors >= 0, numMiniFATSectors <= 65_536,
              numDIFATSectors >= 0, numDIFATSectors <= 65_536 else {
            throw CFBError.corrupted
        }
        let entriesPerSector = sectorSize / 4
        let maxSectors = bytes.count / sectorSize + 1

        func sectorRange(_ sector: UInt32) -> Range<Int>? {
            if sector >= UInt32(CFBReader.fatSector) { return nil }
            let start = (Int(sector) + 1) * sectorSize
            guard start >= 0, start + sectorSize <= bytes.count else { return nil }
            return start..<(start + sectorSize)
        }

        // Build DIFAT
        var difat: [UInt32] = []
        for i in 0..<109 {
            let value = u32(76 + i * 4)
            if value < UInt32(CFBReader.fatSector) { difat.append(value) }
        }
        var difatSector = firstDIFATSector
        var visitedDIFAT = Set<UInt32>()
        var difatSteps = 0
        while difatSector < UInt32(CFBReader.fatSector) && difat.count < numFATSectors {
            guard visitedDIFAT.insert(difatSector).inserted, difatSteps <= numDIFATSectors + 1, difatSteps < maxSectors else {
                throw CFBError.corrupted
            }
            guard let range = sectorRange(difatSector) else { throw CFBError.corrupted }
            let base = range.lowerBound
            for i in 0..<(entriesPerSector - 1) {
                let value = u32(base + i * 4)
                if value < UInt32(CFBReader.fatSector) { difat.append(value) }
            }
            difatSector = u32(base + (entriesPerSector - 1) * 4)
            difatSteps += 1
        }
        guard difat.count >= numFATSectors || numFATSectors == 0 else { throw CFBError.corrupted }

        // Build FAT
        var fatEntries: [UInt32] = []
        fatEntries.reserveCapacity(numFATSectors * entriesPerSector)
        for i in 0..<min(numFATSectors, difat.count) {
            guard let range = sectorRange(difat[i]) else { throw CFBError.corrupted }
            let base = range.lowerBound
            for j in 0..<entriesPerSector {
                fatEntries.append(u32(base + j * 4))
            }
        }
        if fatEntries.isEmpty { throw CFBError.corrupted }
        self.fat = fatEntries

        func chain(start: UInt32, limit: Int) throws -> [UInt32] {
            var result: [UInt32] = []
            var current = start
            var visited = Set<UInt32>()
            let maxSteps = min(limit, maxSectors * 4 + 16)
            while current != CFBReader.endOfChain && current < UInt32(CFBReader.fatSector) {
                guard visited.insert(current).inserted, result.count <= maxSteps else { throw CFBError.corrupted }
                guard Int(current) < fatEntries.count else { throw CFBError.corrupted }
                result.append(current)
                current = fatEntries[Int(current)]
            }
            if current != CFBReader.endOfChain && current < UInt32(CFBReader.fatSector) {
                throw CFBError.corrupted
            }
            return result
        }

        // Read directory
        let dirSectors = try chain(start: firstDirSector, limit: maxSectors)
        guard !dirSectors.isEmpty else { throw CFBError.corrupted }
        var entries: [CFBDirectoryEntry] = []
        let entriesPerDirectorySector = sectorSize / 128
        for sector in dirSectors {
            guard let range = sectorRange(sector) else { throw CFBError.corrupted }
            let base = range.lowerBound
            for i in 0..<entriesPerDirectorySector {
                let offset = base + i * 128
                let type = bytes[offset + 66]
                if type == 0 { continue }
                let nameLength = Int(u16(offset + 64))
                let safeLength = min(64, max(0, nameLength))
                var nameUnits: [UInt16] = []
                var k = 0
                while k + 1 < safeLength {
                    let unit = UInt16(bytes[offset + k]) | (UInt16(bytes[offset + k + 1]) << 8)
                    if unit == 0 { break }
                    nameUnits.append(unit)
                    k += 2
                }
                let name = String(decoding: nameUnits, as: UTF16.self)
                let rawSize = u64(offset + 120)
                let size: UInt64
                if majorVersion == 3 {
                    size = UInt64(u32(offset + 120))
                } else {
                    size = rawSize
                }
                let start = u32(offset + 116)
                entries.append(CFBDirectoryEntry(name: name, type: type, startSector: start, size: size))
            }
        }
        self.entries = entries
        _ = miniCutoff

        // MiniFAT
        if numMiniFATSectors > 0 && firstMiniFATSector < UInt32(CFBReader.fatSector) {
            let miniFatSectors = try chain(start: firstMiniFATSector, limit: maxSectors)
            var mini: [UInt32] = []
            for sector in miniFatSectors {
                guard let range = sectorRange(sector) else { throw CFBError.corrupted }
                let base = range.lowerBound
                for j in 0..<entriesPerSector { mini.append(u32(base + j * 4)) }
            }
            self.miniFAT = mini
        } else {
            self.miniFAT = []
        }

        // Mini stream
        if let root = entries.first(where: { $0.type == 5 }), root.size > 0, root.size <= UInt64(maxStreamSize) {
            let sectors = try chain(start: root.startSector, limit: maxSectors)
            var data: [UInt8] = []
            data.reserveCapacity(Int(min(root.size, UInt64(maxStreamSize))))
            for sector in sectors {
                guard let range = sectorRange(sector) else { throw CFBError.corrupted }
                data.append(contentsOf: bytes[range])
                if data.count >= Int(root.size) { break }
            }
            if data.count > Int(root.size) { data.removeLast(data.count - Int(root.size)) }
            self.miniStream = data
        } else {
            self.miniStream = []
        }

        if entries.contains(where: { $0.name.lowercased() == "_vba_project" || $0.name.lowercased() == "vba" || $0.name.lowercased() == "macros" }) {
            throw CFBError.macroEnabled
        }
        if entries.contains(where: { $0.name.lowercased() == "encryptioninfo" || $0.name.lowercased() == "encryptedpackage" }) {
            throw CFBError.encrypted
        }
    }

    func stream(named name: String) -> Data? {
        guard let entry = entries.first(where: { $0.name.lowercased() == name.lowercased() && $0.type == 2 }) else { return nil }
        guard entry.size <= UInt64(maxStreamSize) else { return nil }
        let size = Int(entry.size)
        if size == 0 { return Data() }
        let cutoff = 4096
        do {
            if size >= cutoff || entry.startSector >= UInt32(CFBReader.fatSector) && entry.startSector != CFBReader.endOfChain && !miniStream.isEmpty && size < cutoff {
                return try readRegular(start: entry.startSector, size: size)
            }
            if size < cutoff && !miniStream.isEmpty {
                return try readMini(start: entry.startSector, size: size)
            }
            return try readRegular(start: entry.startSector, size: size)
        } catch {
            return nil
        }
    }

    private func readRegular(start: UInt32, size: Int) throws -> Data {
        var result = Data()
        result.reserveCapacity(min(size, maxStreamSize))
        var current = start
        var visited = Set<UInt32>()
        let maxSectors = bytes.count / sectorSize + 1
        while current != CFBReader.endOfChain && current < UInt32(CFBReader.fatSector) && result.count < size {
            guard visited.insert(current).inserted, visited.count <= maxSectors, result.count <= maxStreamSize else {
                throw CFBError.corrupted
            }
            guard Int(current) < fat.count else { throw CFBError.corrupted }
            let offset = (Int(current) + 1) * sectorSize
            guard offset >= 0, offset < bytes.count else { throw CFBError.corrupted }
            let length = min(sectorSize, bytes.count - offset)
            let take = min(length, size - result.count)
            result.append(contentsOf: bytes[offset..<(offset + take)])
            if length < sectorSize { break }
            current = fat[Int(current)]
        }
        if current != CFBReader.endOfChain && current < UInt32(CFBReader.fatSector) {
            throw CFBError.corrupted
        }
        guard result.count == size else { throw CFBError.corrupted }
        return result
    }

    private func readMini(start: UInt32, size: Int) throws -> Data {
        var result = Data()
        result.reserveCapacity(size)
        var current = start
        var visited = Set<UInt32>()
        let maxSteps = max(1, miniStream.count / miniSectorSize + 1)
        while current != CFBReader.endOfChain && current < UInt32(CFBReader.fatSector) && result.count < size {
            guard visited.insert(current).inserted, visited.count <= maxSteps else { throw CFBError.corrupted }
            guard Int(current) < miniFAT.count else { throw CFBError.corrupted }
            let offset = Int(current) * miniSectorSize
            guard offset >= 0, offset < miniStream.count else { throw CFBError.corrupted }
            let take = min(miniSectorSize, min(miniStream.count - offset, size - result.count))
            result.append(contentsOf: miniStream[offset..<(offset + take)])
            current = miniFAT[Int(current)]
        }
        if current != CFBReader.endOfChain && current < UInt32(CFBReader.fatSector) {
            throw CFBError.corrupted
        }
        guard result.count == size else { throw CFBError.corrupted }
        return result
    }
}

struct DOCParser {
    func parse(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw ParserError.corruptedContainer
        }
        if data.isEmpty { throw ParserError.emptyFile }
        if data.count > options.maxFileBytes {
            throw ParserError.limitExceeded("размер файла .doc")
        }
        let reader: CFBReader
        do {
            reader = try CFBReader(data: data, maxStreamSize: options.maxFileBytes)
        } catch CFBError.encrypted {
            throw ParserError.encrypted
        } catch CFBError.macroEnabled {
            throw ParserError.macroEnabled
        } catch {
            throw ParserError.corruptedContainer
        }
        guard let wordDoc = reader.stream(named: "WordDocument"), wordDoc.count >= 0x0200 else {
            throw ParserError.corruptedContainer
        }
        let bytes = [UInt8](wordDoc)
        func u16(_ offset: Int) -> UInt16 {
            guard offset + 2 <= bytes.count else { return 0 }
            return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            guard offset + 4 <= bytes.count else { return 0 }
            return UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
        }
        let wIdent = u16(0)
        if wIdent == 0xA5DC {
            throw ParserError.unsupportedFormat("Формат Word 6.0/95 не поддерживается. Пересохраните документ как DOCX.")
        }
        guard wIdent == 0xA5EC else { throw ParserError.corruptedContainer }
        let flags = u16(0x0A)
        if flags & 0x0100 != 0 { throw ParserError.encrypted }
        let use1Table = (flags & 0x0200) != 0
        let tableName = use1Table ? "1Table" : "0Table"
        guard let table = reader.stream(named: tableName), !table.isEmpty else {
            throw ParserError.corruptedContainer
        }
        let tableBytes = [UInt8](table)
        func t32(_ offset: Int) -> UInt32 {
            guard offset + 4 <= tableBytes.count else { return 0 }
            return UInt32(tableBytes[offset]) | (UInt32(tableBytes[offset + 1]) << 8) | (UInt32(tableBytes[offset + 2]) << 16) | (UInt32(tableBytes[offset + 3]) << 24)
        }
        let lid = u16(0x06)
        let codepage: String.Encoding = (lid == 0x0419) ? FormatText.windows1251 : .windowsCP1252
        let fcClx = Int(u32(0x01A2))
        let lcbClx = Int(u32(0x01A6))
        let diagnostics = FormatDiagnosticBag()
        var rawText = ""
        if fcClx >= 0, lcbClx > 0, fcClx + lcbClx <= tableBytes.count {
            rawText = try extractFromPieceTable(
                docBytes: bytes,
                tableBytes: tableBytes,
                fcClx: fcClx,
                lcbClx: lcbClx,
                codepage: codepage,
                maxCharacters: options.maxDocCharacters,
                diagnostics: diagnostics
            )
        } else {
            // Simple fallback for non-complex documents.
            let fcMin = Int(u32(0x0018))
            let fcMac = Int(u32(0x001C))
            if fcMin >= 0, fcMac > fcMin, fcMac <= bytes.count {
                let slice = Data(bytes[fcMin..<fcMac])
                rawText = String(data: slice, encoding: codepage) ?? String(decoding: slice, as: UTF8.self)
                diagnostics.add("doc_structure_heuristic", severity: .warning, message: "Структура .doc восстановлена эвристикой.", location: "doc")
            }
        }
        rawText = cleanWordText(rawText, diagnostics: diagnostics)
        let normalized = FormatText.normalizeText(rawText)
        if normalized.trimmed.isEmpty { throw ParserError.emptyFile }
        if normalized.count > options.maxDocCharacters {
            throw ParserError.limitExceeded("число символов .doc (\(options.maxDocCharacters))")
        }
        let items = try buildItems(from: normalized, diagnostics: diagnostics, options: options)
        if items.isEmpty { throw ParserError.emptyFile }
        if items.count > options.maxDocBlocks {
            throw ParserError.limitExceeded("число блоков .doc (\(options.maxDocBlocks))")
        }
        try checkCharacterAndBlockLimits(text: normalized, items: items, options: options)
        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        return finalizeImport(
            format: .doc,
            parserVersion: FormatRegistry.descriptor(for: .doc).parserVersion,
            items: items,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            footnotes: [],
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: data.sha256Hex,
            h1AsTopics: options.h1AsTopics
        )
    }

    private func extractFromPieceTable(
        docBytes: [UInt8],
        tableBytes: [UInt8],
        fcClx: Int,
        lcbClx: Int,
        codepage: String.Encoding,
        maxCharacters: Int,
        diagnostics: FormatDiagnosticBag
    ) throws -> String {
        let end = fcClx + lcbClx
        var i = fcClx
        var plcStart: Int?
        var plcLength = 0
        while i < end {
            let type = tableBytes[i]
            if type == 0x01 {
                guard i + 3 <= end else { break }
                let cb = Int(tableBytes[i + 1]) | (Int(tableBytes[i + 2]) << 8)
                i += 3 + cb
            } else if type == 0x02 {
                guard i + 5 <= end else { break }
                let lcb = Int(tableBytes[i + 1]) | (Int(tableBytes[i + 2]) << 8) | (Int(tableBytes[i + 3]) << 16) | (Int(tableBytes[i + 4]) << 24)
                guard lcb >= 0, i + 5 + lcb <= end else { throw ParserError.corruptedContainer }
                plcStart = i + 5
                plcLength = lcb
                break
            } else {
                break
            }
        }
        guard let start = plcStart, plcLength >= 16 else {
            throw ParserError.corruptedContainer
        }
        let pieceCount = (plcLength - 4) / 12
        guard pieceCount > 0 else { return "" }
        let cpStart = start
        let pcdStart = start + (pieceCount + 1) * 4
        guard pcdStart + pieceCount * 8 <= tableBytes.count else { throw ParserError.corruptedContainer }
        var output = ""
        var remainingChars = maxCharacters + 1
        for piece in 0..<pieceCount {
            if Task.isCancelled { throw ParserError.cancelled }
            let cpA = readU32(tableBytes, cpStart + piece * 4)
            let cpB = readU32(tableBytes, cpStart + (piece + 1) * 4)
            guard cpB >= cpA else { throw ParserError.corruptedContainer }
            var charCount = Int(cpB - cpA)
            if charCount > remainingChars { charCount = remainingChars }
            if charCount <= 0 { continue }
            remainingChars -= charCount
            let pcd = pcdStart + piece * 8
            let fcRaw = readU32(tableBytes, pcd + 2)
            let compressed = (fcRaw & 0x40000000) != 0
            let offset = Int(fcRaw & 0x3FFFFFFF) / (compressed ? 2 : 1)
            let byteCount = compressed ? charCount : charCount * 2
            guard offset >= 0, offset + byteCount <= docBytes.count else {
                diagnostics.add("doc_stream_corrupted", severity: .warning, message: "Часть текста .doc выходит за границы потока и пропущена.", location: "WordDocument")
                continue
            }
            if compressed {
                let slice = Data(docBytes[offset..<(offset + charCount)])
                if let decoded = String(data: slice, encoding: codepage) {
                    output += decoded
                } else {
                    output += String(decoding: slice, as: UTF8.self)
                }
            } else {
                let slice = Data(docBytes[offset..<(offset + byteCount)])
                if let decoded = String(data: slice, encoding: .utf16LittleEndian) {
                    output += decoded
                } else {
                    output += String(decoding: slice, as: UTF8.self)
                }
            }
            if remainingChars <= 0 { break }
        }
        if output.count > maxCharacters {
            throw ParserError.limitExceeded("число символов .doc (\(maxCharacters))")
        }
        return output
    }

    private func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }

    private func cleanWordText(_ raw: String, diagnostics: FormatDiagnosticBag) -> String {
        var output = ""
        output.reserveCapacity(raw.count)
        var inFieldInstruction = 0
        var fieldDepth = 0
        var sawPicture = false
        for scalar in raw.unicodeScalars {
            let value = scalar.value
            switch value {
            case 0x13:
                fieldDepth += 1
                inFieldInstruction += 1
                continue
            case 0x14:
                if inFieldInstruction > 0 { inFieldInstruction -= 1 }
                continue
            case 0x15:
                if fieldDepth > 0 { fieldDepth -= 1 }
                if inFieldInstruction > 0 { inFieldInstruction -= 1 }
                continue
            default:
                break
            }
            if inFieldInstruction > 0 { continue }
            switch value {
            case 0x0D, 0x07, 0x0C:
                output.append("\n")
            case 0x0B:
                output.append("\n")
            case 0x09:
                output.append("\t")
            case 0x0A:
                output.append("\n")
            case 0x1E, 0x2011:
                output.append("-")
            case 0x1F:
                continue
            case 0x01, 0x02, 0x05, 0x08:
                if !sawPicture {
                    sawPicture = true
                    diagnostics.add("unsupported_object", severity: .warning, message: "Встроенные объекты и изображения .doc заменены заглушкой.", location: "doc")
                }
                output.append("[объект]")
            case 0xF0B7, 0x2022:
                output.append("•")
            case 0xF0A7, 0x25AA:
                output.append("▪")
            case 0xF0D8:
                output.append("•")
            case 0xF0FC:
                output.append("√")
            default:
                if value == 0x00A0 {
                    output.append("\u{00A0}")
                } else if value >= 0x20 || value == 0x0D || value == 0x0A || value == 0x09 {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output
    }

    private static let examRegex = try! NSRegularExpression(
        pattern: #"^(Вопрос|Билет|Тема|Question|Глава|Раздел|Задача)\s*№?\s*\d+"#,
        options: [.caseInsensitive]
    )
    private static let bulletRegex = try! NSRegularExpression(
        pattern: #"^([•◦▪▫‣–—*\-])\s+(.+)$"#
    )
    private static let orderedRegex = try! NSRegularExpression(
        pattern: #"^(\d+[\.\)]|[а-яa-z][\.\)])\s+(.+)$"#,
        options: [.caseInsensitive]
    )

    private func buildItems(from text: String, diagnostics: FormatDiagnosticBag, options: DocumentImportOptions) throws -> [ContentItem] {
        let lines = text.components(separatedBy: "\n")
        var items: [ContentItem] = []
        var headingFound = false
        for line in lines {
            if Task.isCancelled { throw ParserError.cancelled }
            let trimmed = line.trimmed
            if trimmed.isEmpty { continue }
            let ns = trimmed as NSString
            let range = NSRange(location: 0, length: ns.length)
            if Self.examRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
                items.append(.heading(level: 1, text: trimmed))
                headingFound = true
                continue
            }
            if let m = Self.bulletRegex.firstMatch(in: trimmed, options: [], range: range) {
                let marker = ns.substring(with: m.range(at: 1)) == "-" || ns.substring(with: m.range(at: 1)) == "*" ? "•" : ns.substring(with: m.range(at: 1))
                let body = ns.substring(with: m.range(at: 2)).trimmed
                items.append(.listItem(ListItem(level: 0, marker: marker, spans: [InlineSpan.plain(body)]), ordered: false))
                continue
            }
            if let m = Self.orderedRegex.firstMatch(in: trimmed, options: [], range: range) {
                let body = ns.substring(with: m.range(at: 2)).trimmed
                items.append(.listItem(ListItem(level: 0, marker: nil, spans: [InlineSpan.plain(body)]), ordered: true))
                continue
            }
            items.append(.block(.paragraph([InlineSpan.plain(trimmed)])))
        }
        if headingFound {
            diagnostics.add("doc_structure_heuristic", severity: .warning, message: "Заголовки .doc определены эвристически по шаблонам.", location: "structure")
        }
        return items
    }
}
