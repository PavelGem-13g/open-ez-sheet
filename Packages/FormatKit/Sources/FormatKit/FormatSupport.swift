import Foundation
import CoreFoundation
import CryptoKit
import EZSheetCore

final class FormatDiagnosticBag {
    private(set) var items: [Diagnostic] = []
    private var seen = Set<String>()
    private var counts: [String: Int] = [:]

    func add(_ code: String, severity: DiagnosticSeverity = .warning, message: String, location: String? = nil, recoverable: Bool = true) {
        let diagnostic = Diagnostic(code: code, severity: severity, message: message, location: location, recoverable: recoverable)
        let key = "\(code)|\(location ?? "")|\(message)"
        if let index = items.firstIndex(where: { $0.code == code && $0.location == location && $0.message == message }) {
            let count = (counts[key] ?? 1) + 1
            counts[key] = count
            let base = diagnostic.message
            items[index].message = base + " (×\(count))"
            return
        }
        if seen.insert(diagnostic.id).inserted {
            counts[key] = 1
            items.append(diagnostic)
        }
    }
}

struct FormatAsset: Sendable {
    let meta: AssetMeta
    let data: Data
}

final class FormatAssetStore {
    private let options: DocumentImportOptions
    private let diagnostics: FormatDiagnosticBag
    private(set) var assetsByID: [String: AssetMeta] = [:]
    private(set) var assetData: [String: Data] = [:]
    private var idBySHA: [String: String] = [:]
    private(set) var totalBytes = 0

    init(options: DocumentImportOptions, diagnostics: FormatDiagnosticBag) {
        self.options = options
        self.diagnostics = diagnostics
    }

    var sortedAssets: [AssetMeta] {
        assetsByID.values.sorted { $0.id < $1.id }
    }

    @discardableResult
    func add(
        data: Data,
        mime: String,
        fileName: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        location: String? = nil
    ) -> String? {
        if data.isEmpty {
            diagnostics.add("image_corrupted", message: "Изображение пустое.", location: location)
            return nil
        }
        if data.count > options.maxImageBytes {
            diagnostics.add("image_too_large", message: "Изображение превышает лимит размера.", location: location)
            return nil
        }
        if totalBytes + data.count > options.maxTotalImageBytes {
            diagnostics.add("image_too_large", message: "Суммарный размер изображений превышает лимит.", location: location)
            return nil
        }
        let sha = data.sha256Hex
        if let existing = idBySHA[sha], let meta = assetsByID[existing] {
            return meta.id
        }
        let id = "img-" + String(sha.prefix(16))
        let meta = AssetMeta(
            id: id,
            sha256: sha,
            mime: mime,
            width: width,
            height: height,
            byteCount: data.count,
            fileName: fileName
        )
        assetsByID[id] = meta
        assetData[id] = data
        idBySHA[sha] = id
        totalBytes += data.count
        return id
    }
}

final class FormatFootnoteStore {
    private(set) var texts: [String: String]
    private var order: [String] = []
    private var numbers: [String: Int] = [:]

    init(texts: [String: String] = [:]) {
        self.texts = texts
    }

    func define(_ id: String, text: String) {
        texts[id] = text
    }

    func has(_ id: String) -> Bool { texts[id] != nil }

    func reference(_ id: String) -> InlineSpan {
        let number: Int
        if let existing = numbers[id] {
            number = existing
        } else {
            order.append(id)
            number = order.count
            numbers[id] = number
        }
        return InlineSpan(text: "[\(number)]", baseline: 1, footnoteId: "fn-\(id)")
    }

    func resolvedFootnotes() -> [Footnote] {
        order.compactMap { id in
            guard let text = texts[id], !text.isEmpty else { return nil }
            return Footnote(id: "fn-\(id)", text: text)
        }
    }
}

enum FormatText {
    static let windows1251: String.Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0502))
    )
    static let koi8R: String.Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0A02))
    )
    static let cp866: String.Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x041B))
    )
    static let latin1: String.Encoding = .isoLatin1

    struct Decoded {
        let text: String
        let encodingName: String
        let wasAmbiguous: Bool
    }

    static func decode(data: Data, forced: String.Encoding? = nil) throws -> Decoded {
        guard !data.isEmpty else { throw ParserError.emptyFile }
        var bytes = data
        var bomEncoding: String.Encoding?
        var bomName: String?
        if bytes.count >= 3, bytes[bytes.startIndex] == 0xEF, bytes[bytes.startIndex + 1] == 0xBB, bytes[bytes.startIndex + 2] == 0xBF {
            bytes = bytes.dropFirst(3)
            bomEncoding = .utf8
            bomName = "UTF-8"
        } else if bytes.count >= 4, bytes[bytes.startIndex] == 0xFF, bytes[bytes.startIndex + 1] == 0xFE, bytes[bytes.startIndex + 2] == 0x00, bytes[bytes.startIndex + 3] == 0x00 {
            throw ParserError.encodingUnsupported
        } else if bytes.count >= 2, bytes[bytes.startIndex] == 0xFF, bytes[bytes.startIndex + 1] == 0xFE {
            bytes = bytes.dropFirst(2)
            bomEncoding = .utf16LittleEndian
            bomName = "UTF-16 LE"
        } else if bytes.count >= 2, bytes[bytes.startIndex] == 0xFE, bytes[bytes.startIndex + 1] == 0xFF {
            bytes = bytes.dropFirst(2)
            bomEncoding = .utf16BigEndian
            bomName = "UTF-16 BE"
        }
        if bytes.isEmpty { throw ParserError.emptyFile }

        if let forced {
            guard let text = String(data: bytes, encoding: forced) else {
                throw ParserError.encodingUnsupported
            }
            let name = encodingDisplayName(forced)
            return Decoded(text: normalizeText(text), encodingName: name, wasAmbiguous: false)
        }
        if let bomEncoding, let bomName, let text = String(data: bytes, encoding: bomEncoding) {
            return Decoded(text: normalizeText(text), encodingName: bomName, wasAmbiguous: false)
        }
        if let utf8 = String(data: bytes, encoding: .utf8), !utf8.contains("\u{FFFD}") {
            return Decoded(text: normalizeText(utf8), encodingName: "UTF-8", wasAmbiguous: false)
        }
        if let utf16 = detectUTF16WithoutBOM(bytes) {
            return Decoded(text: normalizeText(utf16.text), encodingName: utf16.name, wasAmbiguous: false)
        }

        let candidates: [(String.Encoding, String)] = [
            (windows1251, "Windows-1251"),
            (koi8R, "KOI8-R"),
            (cp866, "CP866"),
            (latin1, "ISO-8859-1")
        ]
        var best: (Int, String.Encoding, String)?
        for (encoding, name) in candidates {
            guard let decoded = String(data: bytes, encoding: encoding) else { continue }
            let score = legacyScore(decoded)
            if best == nil || score > best!.0 {
                best = (score, encoding, name)
            }
        }
        guard let best, best.0 > 0, let decoded = String(data: bytes, encoding: best.1) else {
            throw ParserError.encodingUnsupported
        }
        let normalized = normalizeText(decoded)
        return Decoded(text: normalized, encodingName: best.2, wasAmbiguous: true)
    }

    private static func detectUTF16WithoutBOM(_ data: Data) -> (text: String, name: String)? {
        guard data.count >= 4, data.count.isMultiple(of: 2) else { return nil }
        var evenZeros = 0
        var oddZeros = 0
        let sample = min(data.count, 4096)
        for i in 0..<sample {
            let byte = data[data.startIndex + i]
            if byte == 0 {
                if i % 2 == 0 { evenZeros += 1 } else { oddZeros += 1 }
            }
        }
        let half = max(1, sample / 2)
        if oddZeros * 5 > half && evenZeros * 10 < oddZeros,
           let text = String(data: data, encoding: .utf16LittleEndian), isMostlyPrintable(text) {
            return (text, "UTF-16 LE")
        }
        if evenZeros * 5 > half && oddZeros * 10 < evenZeros,
           let text = String(data: data, encoding: .utf16BigEndian), isMostlyPrintable(text) {
            return (text, "UTF-16 BE")
        }
        return nil
    }

    private static func legacyScore(_ text: String) -> Int {
        let lower = text.lowercased()
        var score = 0
        let russian = Array("оеаинтсрвлкмдпуяыьгзбчйхжшюцщэфъё")
        let weights: [Character: Int] = [
            "о": 9, "е": 9, "а": 8, "и": 8, "н": 7, "т": 7, "с": 6, "р": 6, "в": 5, "л": 5,
            "к": 4, "м": 4, "д": 4, "п": 4, "у": 3, "я": 3, "ы": 2, "ь": 2, "г": 2, "з": 2,
            "б": 2, "ч": 2, "й": 2, "х": 2, "ж": 2, "ш": 2, "ю": 1, "ц": 1, "щ": 1, "э": 1,
            "ф": 1, "ъ": 1, "ё": 3
        ]
        for ch in lower {
            if let w = weights[ch] { score += w }
            else if ch.isASCII && ch.isLetter { score += 1 }
            else if ch.isNumber || ch.isWhitespace || ch.isPunctuation { score += 0 }
            else if ch.unicodeScalars.allSatisfy({ $0.value < 0x20 }) { score -= 20 }
        }
        _ = russian
        for token in [" и ", " в ", " на ", " не ", " что ", " с ", " по ", " для "] {
            if lower.contains(token) { score += 40 }
        }
        // Rare replacement or private-use characters indicate a wrong decoding.
        if lower.contains("\u{FFFD}") { score -= 500 }
        if lower.unicodeScalars.contains(where: { (0xE000...0xF8FF).contains($0.value) }) { score -= 300 }
        return score
    }

    private static func isMostlyPrintable(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var printable = 0
        var total = 0
        for scalar in text.unicodeScalars {
            total += 1
            if scalar.value == 0x09 || scalar.value == 0x0A || scalar.value == 0x0D || scalar.value >= 0x20 {
                printable += 1
            }
        }
        return total > 0 && Double(printable) / Double(total) > 0.9
    }

    static func normalizeText(_ raw: String, expandTabs: Bool = true) -> String {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        text = text.precomposedStringWithCanonicalMapping
        var cleaned = String.UnicodeScalarView()
        cleaned.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if scalar.value == 0x0A || scalar.value == 0x09 {
                cleaned.append(scalar)
            } else if scalar.value == 0x200B || scalar.value == 0xFEFF {
                continue
            } else if scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) {
                continue
            } else {
                cleaned.append(scalar)
            }
        }
        text = String(cleaned)
        if expandTabs {
            text = text.replacingOccurrences(of: "\t", with: "    ")
        }
        var lines = text.components(separatedBy: "\n")
        for i in lines.indices {
            while lines[i].hasSuffix(" ") {
                lines[i].removeLast()
            }
        }
        text = lines.joined(separator: "\n")
        return text
    }

    static func encodingDisplayName(_ encoding: String.Encoding) -> String {
        if encoding == .utf8 { return "UTF-8" }
        if encoding == .utf16 || encoding == .utf16LittleEndian { return "UTF-16 LE" }
        if encoding == .utf16BigEndian { return "UTF-16 BE" }
        if encoding == windows1251 { return "Windows-1251" }
        if encoding == koi8R { return "KOI8-R" }
        if encoding == cp866 { return "CP866" }
        if encoding == latin1 { return "ISO-8859-1" }
        return "CP\(encoding.rawValue)"
    }

    static func mimeType(forPath path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "heic", "heif": return "image/heic"
        case "tif", "tiff": return "image/tiff"
        case "svg": return "image/svg+xml"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        default: return "application/octet-stream"
        }
    }

    static func normalizeURL(_ raw: String) -> String? {
        let value = raw.trimmed
        guard !value.isEmpty, value.count <= 2048 else { return nil }
        let lower = value.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") else {
            return nil
        }
        // Reject control characters and embedded whitespace in URLs.
        if value.unicodeScalars.contains(where: { $0.value < 0x20 || $0 == " " }) { return nil }
        return value
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "&", let semi = text[index...].firstIndex(of: ";"), text.distance(from: index, to: semi) <= 10 {
                let entity = String(text[text.index(after: index)..<semi])
                var replacement: String?
                switch entity.lowercased() {
                case "amp": replacement = "&"
                case "lt": replacement = "<"
                case "gt": replacement = ">"
                case "quot": replacement = "\""
                case "apos": replacement = "'"
                case "nbsp": replacement = "\u{00A0}"
                case "mdash": replacement = "—"
                case "ndash": replacement = "–"
                case "laquo": replacement = "«"
                case "raquo": replacement = "»"
                case "copy": replacement = "©"
                case "hellip": replacement = "…"
                default:
                    if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                        if let code = UInt32(entity.dropFirst(2), radix: 16), let scalar = UnicodeScalar(code) {
                            replacement = String(scalar)
                        }
                    } else if entity.hasPrefix("#") {
                        if let code = UInt32(entity.dropFirst()), let scalar = UnicodeScalar(code) {
                            replacement = String(scalar)
                        }
                    }
                }
                if let replacement {
                    result += replacement
                    index = text.index(after: semi)
                    continue
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    static func stripHTMLTags(_ text: String) -> String {
        var result = ""
        var inside = false
        for ch in text {
            if ch == "<" { inside = true }
            else if ch == ">" { inside = false }
            else if !inside { result.append(ch) }
        }
        return decodeEntities(result)
    }

    static func looksLikeText(_ data: Data) -> Bool {
        if data.isEmpty { return false }
        if data.count >= 3, data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF { return true }
        if data.count >= 2, (data[0] == 0xFF && data[1] == 0xFE) || (data[0] == 0xFE && data[1] == 0xFF) { return true }
        let sample = data.prefix(4096)
        var printable = 0
        var zero = 0
        for byte in sample {
            if byte == 0 { zero += 1 }
            else if byte == 0x09 || byte == 0x0A || byte == 0x0D || byte >= 0x20 { printable += 1 }
        }
        if zero > sample.count / 4 { return true } // possible UTF-16
        return Double(printable) / Double(sample.count) > 0.9
    }
}

public extension Data {
    var formatSHA256Hex: String {
        SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }
}
