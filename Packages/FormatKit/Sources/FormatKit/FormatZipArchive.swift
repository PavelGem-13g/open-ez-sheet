import Foundation
import ZIPFoundation
import EZSheetCore

final class FormatZipArchive {
    let url: URL
    let options: DocumentImportOptions
    private let archive: Archive
    private let entries: [String: Entry]
    let totalUncompressedBytes: Int

    init(url: URL, options: DocumentImportOptions, allowMacros: Bool = false) throws {
        self.url = url
        self.options = options
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        if fileSize == 0 { throw ParserError.emptyFile }
        if fileSize > options.maxFileBytes {
            throw ParserError.limitExceeded("размер файла")
        }
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw ParserError.corruptedContainer
        }
        self.archive = archive
        var map: [String: Entry] = [:]
        var count = 0
        var uncompressed = 0
        for entry in archive {
            if Task.isCancelled { throw ParserError.cancelled }
            count += 1
            if count > options.maxZipEntries {
                throw ParserError.limitExceeded("число записей ZIP")
            }
            let path = entry.path
            if path.hasPrefix("/") || path.contains("\\") || path.split(separator: "/").contains("..") {
                throw ParserError.limitExceeded("недопустимый путь внутри ZIP")
            }
            if entry.type == .symlink {
                throw ParserError.limitExceeded("символические ссылки в ZIP")
            }
            let size64 = entry.uncompressedSize
            let compressed64 = entry.compressedSize
            if size64 > UInt64(Int.max) || compressed64 > UInt64(Int.max) {
                throw ParserError.limitExceeded("размер записи ZIP")
            }
            let size = Int(size64)
            let compressed = Int(compressed64)
            if entry.type == .file {
                uncompressed += size
                if uncompressed > options.maxZipUncompressedBytes {
                    throw ParserError.limitExceeded("распакованный размер архива")
                }
                if size > 0 {
                    if compressed == 0 {
                        throw ParserError.limitExceeded("нулевой сжатый размер записи")
                    }
                    let ratio = Double(size) / Double(compressed)
                    if ratio > options.maxZipCompressionRatio {
                        throw ParserError.limitExceeded("коэффициент сжатия записи \(path)")
                    }
                }
            }
            let lower = path.lowercased()
            if !allowMacros && (lower.hasSuffix("vbaproject.bin") || lower.contains("/vbadata.xml") || lower.contains("_vba_project")) {
                throw ParserError.macroEnabled
            }
            if lower == "encryptioninfo" || lower == "encryptedpackage" || lower.contains("/encryptioninfo") {
                throw ParserError.encrypted
            }
            map[path] = entry
        }
        self.entries = map
        self.totalUncompressedBytes = uncompressed
        guard !map.isEmpty else { throw ParserError.corruptedContainer }
    }

    var paths: [String] { Array(entries.keys).sorted() }
    func contains(_ path: String) -> Bool { entries[path] != nil }

    func data(for path: String, maxBytes: Int? = nil) throws -> Data {
        guard let entry = entries[path], entry.type == .file else {
            throw ParserError.corruptedContainer
        }
        let limit = maxBytes ?? options.maxTextBytes
        if entry.uncompressedSize > UInt64(limit) {
            throw ParserError.limitExceeded("размер части \(path)")
        }
        var result = Data()
        result.reserveCapacity(Int(entry.uncompressedSize))
        do {
            _ = try archive.extract(entry, skipCRC32: false) { chunk in
                result.append(chunk)
            }
        } catch {
            throw ParserError.corruptedContainer
        }
        if result.count > limit {
            throw ParserError.limitExceeded("размер части \(path)")
        }
        return result
    }

    func text(for path: String, maxBytes: Int? = nil) throws -> String {
        let data = try data(for: path, maxBytes: maxBytes)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ParserError.encodingUnsupported
        }
        return text
    }

    static func normalizePath(_ path: String) -> String? {
        var value = path
        if let hash = value.firstIndex(of: "#") { value = String(value[..<hash]) }
        if let query = value.firstIndex(of: "?") { value = String(value[..<query]) }
        value = value.removingPercentEncoding ?? value
        if value.hasPrefix("/") { value.removeFirst() }
        var components: [String] = []
        for part in value.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                guard !components.isEmpty else { return nil }
                components.removeLast()
            } else if part.contains("\\") || part.contains("\0") {
                return nil
            } else {
                components.append(String(part))
            }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }

    static func resolve(base: String, target: String) -> String? {
        if let hash = target.firstIndex(of: "#") {
            let fragment = String(target[target.index(after: hash)...])
            if !fragment.isEmpty, target.hasPrefix("#") {
                return "#" + fragment
            }
        }
        let decoded = target.removingPercentEncoding ?? target
        if decoded.hasPrefix("#") { return decoded }
        if decoded.contains("://") { return nil }
        let dir: String
        if let slash = base.lastIndex(of: "/") {
            dir = String(base[..<slash])
        } else {
            dir = ""
        }
        let combined = decoded.hasPrefix("/") ? decoded : (dir.isEmpty ? decoded : dir + "/" + decoded)
        return normalizePath(combined)
    }
}
