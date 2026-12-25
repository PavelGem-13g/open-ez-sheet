import Foundation
import EZSheetCore

enum FormatDetector {
    private static let macroExtensions: Set<String> = ["docm", "xlsm", "pptm", "dotm", "xlam", "ppam"]
    private static let officeUnsupportedExtensions: Set<String> = ["xlsx", "xls", "pptx", "ppt", "odp", "ods", "pages", "numbers", "key", "zip", "rar", "7z", "tar", "gz"]

    static func detect(url: URL, options: DocumentImportOptions = .default) throws -> DetectedFormat {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        if fileSize == 0 { throw ParserError.emptyFile }
        if fileSize > options.maxFileBytes {
            throw ParserError.limitExceeded("размер файла")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ParserError.corruptedContainer
        }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: min(fileSize, 256 * 1024))) ?? Data()
        let name = url.lastPathComponent
        return try detect(prefix: prefix, url: url, fileName: name, options: options)
    }

    static func detect(data: Data, fileName: String, options: DocumentImportOptions = .default) throws -> DetectedFormat {
        if data.isEmpty { throw ParserError.emptyFile }
        if data.count > options.maxFileBytes {
            throw ParserError.limitExceeded("размер файла")
        }
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("ezsheet-detect-\(UUID().uuidString)-\(fileName)")
        do {
            try data.write(to: tempURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            return try detect(prefix: Data(data.prefix(256 * 1024)), url: tempURL, fileName: fileName, options: options)
        }
    }

    private static func detect(prefix: Data, url: URL, fileName: String, options: DocumentImportOptions) throws -> DetectedFormat {
        let lowerName = fileName.lowercased()
        var originalExt = (fileName as NSString).pathExtension.lowercased()
        if lowerName.hasSuffix(".fb2.zip") { originalExt = "fb2.zip" }
        if macroExtensions.contains(originalExt) {
            throw ParserError.macroEnabled
        }
        let bytes = [UInt8](prefix.prefix(32))
        func result(_ format: ImportFormat) -> DetectedFormat {
            let descriptor = FormatRegistry.descriptor(for: format)
            let matches: Bool
            if originalExt.isEmpty {
                matches = true
            } else if format == .fb2 && lowerName.hasSuffix(".fb2.zip") {
                matches = true
            } else {
                matches = descriptor.extensions.contains(originalExt)
            }
            let actualExt = descriptor.extensions.first ?? format.rawValue
            return DetectedFormat(format: format, extensionMatches: matches, originalExtension: originalExt, actualExtension: actualExt)
        }

        // magic bytes first
        if startsWith(prefix, [0x25, 0x50, 0x44, 0x46, 0x2D]) || prefix.range(of: Data("%PDF-".utf8)) != nil && prefix.prefix(1024).range(of: Data("%PDF-".utf8)) != nil {
            return result(.pdf)
        }
        if startsWith(prefix, Array("{\\rtf".utf8)) { return result(.rtf) }
        if startsWith(prefix, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) { return result(.doc) }
        if startsWith(prefix, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return result(.image) }
        if startsWith(prefix, [0xFF, 0xD8, 0xFF]) { return result(.image) }
        if bytes.count >= 12, Array(bytes[4..<8]) == Array("ftyp".utf8) {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
            if ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1"].contains(brand) {
                return result(.image)
            }
        }
        if startsWith(prefix, [0x50, 0x4B, 0x03, 0x04]) || startsWith(prefix, [0x50, 0x4B, 0x05, 0x06]) {
            return try detectZip(url: url, fileName: fileName, originalExt: originalExt, options: options, result: result)
        }

        let head = String(decoding: prefix.prefix(64 * 1024), as: UTF8.self)
        let headLower = head.lowercased()
        if headLower.contains("<fictionbook") {
            return result(.fb2)
        }
        if headLower.contains("<!doctype html") || headLower.contains("<html") || headLower.contains("<xhtml") {
            return result(.html)
        }

        switch originalExt {
        case "pdf": return result(.pdf)
        case "rtf": return result(.rtf)
        case "doc": return result(.doc)
        case "docx": return result(.docx)
        case "odt": return result(.odt)
        case "epub": return result(.epub)
        case "fb2", "fb2.zip": return result(.fb2)
        case "tex": return result(.tex)
        case "texz": return result(.texz)
        case "md", "markdown", "mdown", "mkd": return result(.markdown)
        case "html", "htm", "xhtml": return result(.html)
        case "txt", "text": return result(.txt)
        case "png", "jpg", "jpeg", "heic", "heif": return result(.image)
        case "xlsx", "xls", "pptx", "ppt", "odp", "ods":
            throw ParserError.unsupportedFormat("Форматы таблиц и презентаций не поддерживаются. Сохраните материал как DOCX или PDF.")
        case "zip":
            throw ParserError.unsupportedFormat("ZIP-архив не является документом. Поддерживаются .texz и .fb2.zip.")
        default:
            break
        }

        if FormatText.looksLikeText(prefix) {
            // Unknown extension: plain text is the safest fallback.
            return result(.txt)
        }
        let supported = FormatRegistry.supportedFormatNames
        throw ParserError.unsupportedFormat("Формат файла не поддерживается. Поддерживаемые форматы: \(supported).")
    }

    private static func detectZip(
        url: URL,
        fileName: String,
        originalExt: String,
        options: DocumentImportOptions,
        result: (ImportFormat) -> DetectedFormat
    ) throws -> DetectedFormat {
        let archive: FormatZipArchive
        do {
            archive = try FormatZipArchive(url: url, options: options)
        } catch let error as ParserError {
            switch error {
            case .macroEnabled, .encrypted, .limitExceeded:
                throw error
            default:
                if originalExt == "docx" { return result(.docx) }
                if originalExt == "odt" { throw ParserError.corruptedContainer }
                if originalExt == "epub" { throw ParserError.corruptedContainer }
                if originalExt == "texz" { throw ParserError.corruptedContainer }
                throw ParserError.unsupportedFormat("ZIP-архив повреждён или не является поддерживаемым документом.")
            }
        }
        let paths = archive.paths
        let lowerPaths = paths.map { $0.lowercased() }
        if lowerPaths.contains(where: { $0.hasSuffix("vbaproject.bin") || $0.contains("_vba_project") || $0.hasSuffix("/vbadata.xml") }) {
            throw ParserError.macroEnabled
        }
        if lowerPaths.contains(where: { $0.hasSuffix("encryptioninfo") || $0.hasSuffix("encryptedpackage") }) {
            throw ParserError.encrypted
        }
        if archive.contains("[Content_Types].xml") {
            if archive.contains("word/document.xml") || lowerPaths.contains(where: { $0.hasPrefix("word/") }) {
                return result(.docx)
            }
            if lowerPaths.contains(where: { $0.hasPrefix("xl/") }) {
                throw ParserError.unsupportedFormat("Таблицы Excel не поддерживаются. Сохраните материал как DOCX или PDF.")
            }
            if lowerPaths.contains(where: { $0.hasPrefix("ppt/") }) {
                throw ParserError.unsupportedFormat("Презентации PowerPoint не поддерживаются. Сохраните материал как DOCX или PDF.")
            }
            throw ParserError.unsupportedFormat("Контейнер OOXML не является текстовым документом.")
        }
        var mimetype = ""
        if archive.contains("mimetype") {
            mimetype = (try? archive.text(for: "mimetype", maxBytes: 4096))?.trimmed ?? ""
        }
        if mimetype == "application/epub+zip" || (archive.contains("META-INF/container.xml") && originalExt == "epub") {
            return result(.epub)
        }
        if mimetype == "application/vnd.oasis.opendocument.text" || (archive.contains("content.xml") && originalExt == "odt") {
            return result(.odt)
        }
        if mimetype.hasPrefix("application/vnd.oasis.opendocument.") {
            throw ParserError.unsupportedFormat("Документы ODF этого типа не поддерживаются. Поддерживается только OpenDocument Text (.odt).")
        }
        if originalExt == "texz" || lowerPaths.contains(where: { $0.hasSuffix(".tex") }) && !archive.contains("META-INF/container.xml") {
            if archive.paths.contains(where: { $0.lowercased().hasSuffix(".tex") }) {
                return result(.texz)
            }
        }
        if lowerPaths.contains(where: { $0.hasSuffix(".fb2") }) && (originalExt == "fb2.zip" || originalExt == "zip") {
            let fb2Entries = paths.filter { $0.lowercased().hasSuffix(".fb2") }
            if fb2Entries.count == 1 {
                return result(.fb2)
            }
        }
        if originalExt == "docx" { return result(.docx) }
        if originalExt == "odt" { return result(.odt) }
        if originalExt == "epub" { return result(.epub) }
        throw ParserError.unsupportedFormat("ZIP-архив не является документом. Поддерживаются .docx, .odt, .epub, .texz и .fb2.zip.")
    }

    private static func startsWith(_ data: Data, _ bytes: [UInt8]) -> Bool {
        guard data.count >= bytes.count else { return false }
        for (i, b) in bytes.enumerated() where data[data.startIndex + i] != b { return false }
        return true
    }
}
