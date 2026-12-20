import Foundation
import ZIPFoundation
import EZSheetCore

struct Relationship {
    let id: String
    let type: String
    let target: String
    let isExternal: Bool
}

final class DocxArchive {
    let url: URL
    let options: ParseOptions
    private let archive: Archive
    private let entries: [String: Entry]
    let totalUncompressedBytes: Int

    init(url: URL, options: ParseOptions) throws {
        self.url = url
        self.options = options
        let ext = url.pathExtension.lowercased()
        if ext == "docm" {
            throw ParserError.macroEnabled
        }
        if ext == "doc" {
            throw ParserError.notOOXML
        }
        guard FileManager.default.fileExists(atPath: url.path) else { throw ParserError.invalidZip }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        if fileSize == 0 { throw ParserError.emptyFile }
        if fileSize > options.maxCompressedBytes {
            throw ParserError.limitExceeded("сжатый размер файла")
        }

        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw ParserError.invalidZip
        }
        self.archive = archive

        var map: [String: Entry] = [:]
        var count = 0
        var uncompressed = 0
        for entry in archive {
            if Task.isCancelled { throw ParserError.cancelled }
            count += 1
            if count > options.maxEntries {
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
                if uncompressed > options.maxUncompressedBytes {
                    throw ParserError.limitExceeded("распакованный размер пакета")
                }
                if size > 0 {
                    if compressed == 0 {
                        throw ParserError.limitExceeded("нулевой сжатый размер записи")
                    }
                    let ratio = Double(size) / Double(compressed)
                    if ratio > options.maxCompressionRatio {
                        throw ParserError.limitExceeded("коэффициент сжатия записи \(path)")
                    }
                }
            }
            let lower = path.lowercased()
            if lower.hasSuffix("vbaproject.bin") || lower.contains("/vbadata.xml") {
                throw ParserError.macroEnabled
            }
            if lower == "encryptioninfo" || lower == "encryptedpackage" || lower.contains("/encryptioninfo") {
                throw ParserError.encrypted
            }
            map[path] = entry
        }
        self.entries = map
        self.totalUncompressedBytes = uncompressed
        guard !map.isEmpty else { throw ParserError.invalidZip }
        // Reject old binary .doc / OLE files early: a valid DOCX must have content types.
        guard map["[Content_Types].xml"] != nil else { throw ParserError.notOOXML }
    }

    func contains(_ path: String) -> Bool { entries[path] != nil }

    func entryPaths() -> [String] { Array(entries.keys).sorted() }

    func data(for path: String, xml: Bool = false) throws -> Data {
        guard let entry = entries[path], entry.type == .file else {
            throw ParserError.missingMainPart
        }
        if xml && entry.uncompressedSize > UInt64(options.maxXMLBytes) {
            throw ParserError.limitExceeded("размер XML-части \(path)")
        }
        var result = Data()
        result.reserveCapacity(Int(entry.uncompressedSize))
        do {
            _ = try archive.extract(entry, skipCRC32: false) { chunk in
                result.append(chunk)
            }
        } catch {
            throw ParserError.xmlMalformed("\(path): не удалось распаковать (\(error.localizedDescription))")
        }
        if xml && result.count > options.maxXMLBytes {
            throw ParserError.limitExceeded("размер XML-части \(path)")
        }
        return result
    }

    func xml(for path: String) throws -> XMLNode {
        let data = try data(for: path, xml: true)
        return try XMLTreeParser.parse(data: data, partName: path, maxDepth: options.maxXMLDepth)
    }

    /// Resolves an OPC relationship target relative to a part path. Returns nil if it escapes the package.
    static func resolveTarget(basePart: String, target: String) -> String? {
        if target.isEmpty { return nil }
        var decoded = target
        if let percent = target.removingPercentEncoding { decoded = percent }
        if decoded.hasPrefix("http://") || decoded.hasPrefix("https://") || decoded.hasPrefix("mailto:") {
            return decoded
        }
        if decoded.hasPrefix("/") { decoded.removeFirst() }
        if decoded.contains("\\") { return nil }
        let baseDir = (basePart as NSString).deletingLastPathComponent
        var components: [String] = baseDir.isEmpty ? [] : baseDir.split(separator: "/").map(String.init)
        for piece in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(piece)
            if part == "." { continue }
            if part == ".." {
                if components.isEmpty { return nil }
                components.removeLast()
            } else {
                components.append(part)
            }
        }
        return components.joined(separator: "/")
    }

    static func relsPath(for part: String) -> String {
        if part.isEmpty { return "_rels/.rels" }
        let dir = (part as NSString).deletingLastPathComponent
        let file = (part as NSString).lastPathComponent
        return dir.isEmpty ? "_rels/\(file).rels" : "\(dir)/_rels/\(file).rels"
    }

    func relationships(for part: String) throws -> [String: Relationship] {
        let path = Self.relsPath(for: part)
        guard contains(path) else { return [:] }
        let root = try xml(for: path)
        var result: [String: Relationship] = [:]
        for rel in root.childrenNamed("Relationship") {
            guard let id = rel.attr("Id"), let type = rel.attr("Type"), let target = rel.attr("Target") else { continue }
            let external = (rel.attr("TargetMode")?.lowercased() == "external")
            result[id] = Relationship(id: id, type: type, target: target, isExternal: external)
        }
        return result
    }

    func mainDocumentPath() throws -> String {
        let root = try xml(for: "_rels/.rels")
        for rel in root.childrenNamed("Relationship") {
            guard let type = rel.attr("Type"), let target = rel.attr("Target") else { continue }
            if type.hasSuffix("/officeDocument") {
                guard let resolved = Self.resolveTarget(basePart: "", target: target), contains(resolved) else {
                    throw ParserError.missingMainPart
                }
                return resolved
            }
        }
        // Fallback for slightly broken producers: conventional path.
        if contains("word/document.xml") { return "word/document.xml" }
        throw ParserError.missingMainPart
    }

    func validateContentTypes(mainPart: String) throws {
        let root = try xml(for: "[Content_Types].xml")
        for override in root.childrenNamed("Override") {
            let part = override.attr("PartName")?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
            let type = override.attr("ContentType")?.lowercased() ?? ""
            if part.caseInsensitiveCompare(mainPart) == .orderedSame {
                if type.contains("macroenabled") || type.contains("vbaproject") {
                    throw ParserError.macroEnabled
                }
                if type.contains("encrypted") {
                    throw ParserError.encrypted
                }
                if !type.contains("wordprocessingml") && !type.contains("officedocument") {
                    throw ParserError.notOOXML
                }
            }
        }
        if contains("word/vbaProject.bin") { throw ParserError.macroEnabled }
        if contains("EncryptionInfo") || contains("EncryptedPackage") { throw ParserError.encrypted }
    }
}
