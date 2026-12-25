import Foundation
import ZIPFoundation
import EZSheetCore
import EZSheetStore

public enum SyncBundleCodec {
    public static func bundleId(subjectId: String, revision: Int) -> String {
        let safe = sanitizeSegment(subjectId)
        return "subject-\(safe)-\(revision)"
    }

    public static func sanitizeSegment(_ raw: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let mapped = raw.map { allowed.contains($0) ? $0 : "_" }
        let result = String(mapped)
        if result.isEmpty || result == "." || result == ".." { return "item" }
        return result
    }

    public static func build(
        snapshot: SubjectSnapshot,
        assetData: [String: Data],
        now: Date = Date(),
        baseDirectory: URL? = nil
    ) throws -> BuiltBundle {
        try Task.checkCancellation()
        let subject = snapshot.subject
        guard subject.revision >= 1 else { throw SyncError.invalidManifest("revision должен быть ≥ 1") }
        let bundleId = bundleId(subjectId: subject.id, revision: subject.revision)
        let root = baseDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("ezsheet-sync-build", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent("\(bundleId)-\(UUID().uuidString.lowercased())", isDirectory: true)
        let topicsDir = directory.appendingPathComponent("topics", isDirectory: true)
        let assetsDir = directory.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: topicsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var topicRefs: [BundleTopicRef] = []
        var assetRefs: [BundleAssetRef] = []
        var totalBytes = 0
        var filesToZip: [(relativePath: String, data: Data)] = []

        for topic in snapshot.topics.sorted(by: { ($0.ordinal, $0.id) < ($1.ordinal, $1.id) }) {
            let data = try CanonicalJSON.encode(topic)
            let name = "topic-\(String(format: "%03d", topic.ordinal))-\(sanitizeSegment(topic.id)).json"
            let relative = "topics/\(name)"
            let sha = data.sha256Hex
            topicRefs.append(BundleTopicRef(
                id: topic.id,
                ordinal: topic.ordinal,
                title: topic.title,
                path: relative,
                sha256: sha,
                byteCount: data.count
            ))
            totalBytes += data.count
            filesToZip.append((relative, data))
            try writeProtected(data, to: topicsDir.appendingPathComponent(name))
        }

        for meta in snapshot.assets.sorted(by: { $0.id < $1.id }) {
            guard let data = assetData[meta.id] else {
                throw SyncError.missingFile("assets/\(meta.id)")
            }
            let sha = data.sha256Hex
            guard sha == meta.sha256 else {
                throw SyncError.hashMismatch("asset \(meta.id)")
            }
            let relative = "assets/\(sanitizeSegment(meta.id))"
            var safeMeta = meta
            safeMeta.byteCount = data.count
            assetRefs.append(BundleAssetRef(meta: safeMeta, path: relative))
            totalBytes += data.count
            filesToZip.append((relative, data))
            try writeProtected(data, to: assetsDir.appendingPathComponent(sanitizeSegment(meta.id)))
        }

        let manifest = BundleManifest(
            bundleId: bundleId,
            subjectId: subject.id,
            revision: subject.revision,
            contentHash: subject.contentHash,
            generatedAt: now,
            title: subject.title,
            subtitle: subject.subtitle,
            colorHex: subject.colorHex,
            subjectCreatedAt: subject.createdAt,
            subjectUpdatedAt: subject.updatedAt,
            topics: topicRefs,
            assets: assetRefs,
            footnotes: subject.footnotes,
            totalUncompressedBytes: totalBytes
        )
        let manifestData = try CanonicalJSON.encode(manifest)
        try writeProtected(manifestData, to: directory.appendingPathComponent("manifest.json"))
        filesToZip.append(("manifest.json", manifestData))

        // Each build gets its own file URL: concurrent syncs of the same revision must not
        // overwrite an archive that is still being handed to WatchConnectivity.
        let zipURL = root.appendingPathComponent("\(bundleId)-\(UUID().uuidString.lowercased()).zip")
        let archive = try Archive(url: zipURL, accessMode: .create)
        for item in filesToZip.sorted(by: { $0.relativePath < $1.relativePath }) {
            try Task.checkCancellation()
            let data = item.data
            let zipPath = "\(bundleId)/\(item.relativePath)"
            try archive.addEntry(
                with: zipPath,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: .deflate,
                provider: { position, size in
                    let start = Int(position)
                    let end = min(start + size, data.count)
                    if start >= data.count { return Data() }
                    return data.subdata(in: start..<end)
                }
            )
        }
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: zipURL.path
        )
        #endif
        let attrs = try FileManager.default.attributesOfItem(atPath: zipURL.path)
        let byteCount = (attrs[.size] as? NSNumber)?.intValue ?? 0
        return BuiltBundle(
            bundleId: bundleId,
            fileURL: zipURL,
            manifest: manifest,
            byteCount: byteCount,
            directoryURL: directory
        )
    }

    private static func writeProtected(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }

    public static func validate(
        bundleURL: URL,
        limits: SyncLimits = .default,
        expectedSubjectId: String? = nil
    ) throws -> ValidatedBundle {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw SyncError.invalidBundle("файл не найден") }
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: bundleURL.path)
        let compressedSize = (fileAttrs[.size] as? NSNumber)?.intValue ?? 0
        if compressedSize == 0 { throw SyncError.invalidBundle("пустой файл") }
        if compressedSize > limits.maxCompressedBytes {
            throw SyncError.limitExceeded("сжатый размер бандла")
        }

        let archive: Archive
        do {
            archive = try Archive(url: bundleURL, accessMode: .read)
        } catch {
            throw SyncError.invalidBundle("не удалось открыть ZIP")
        }

        var entries: [String: Entry] = [:]
        var count = 0
        var declaredTotal = 0
        for entry in archive {
            try Task.checkCancellation()
            count += 1
            if count > limits.maxEntries { throw SyncError.limitExceeded("число записей ZIP") }
            let path = entry.path
            if path.hasPrefix("/") || path.contains("\\") || path.split(separator: "/").contains("..") || path.contains("\0") {
                throw SyncError.limitExceeded("недопустимый путь в ZIP")
            }
            if entry.type == .symlink { throw SyncError.limitExceeded("символическая ссылка в ZIP") }
            if entry.type == .directory { continue }
            if entry.type != .file { throw SyncError.limitExceeded("специальный файл в ZIP") }
            let size64 = entry.uncompressedSize
            let compressed64 = entry.compressedSize
            if size64 > UInt64(Int.max) || compressed64 > UInt64(Int.max) {
                throw SyncError.limitExceeded("размер записи ZIP")
            }
            let size = Int(size64)
            let compressed = Int(compressed64)
            if size > limits.maxSingleFileBytes {
                throw SyncError.limitExceeded("размер файла \(path)")
            }
            declaredTotal += size
            if declaredTotal > limits.maxUncompressedBytes {
                throw SyncError.limitExceeded("распакованный размер бандла")
            }
            if size > 0 {
                if compressed == 0 { throw SyncError.limitExceeded("нулевой сжатый размер \(path)") }
                let ratio = Double(size) / Double(compressed)
                if ratio > limits.maxCompressionRatio {
                    throw SyncError.limitExceeded("коэффициент сжатия \(path)")
                }
            }
            if entries[path] != nil { throw SyncError.invalidBundle("дублирующийся путь \(path)") }
            entries[path] = entry
        }
        guard !entries.isEmpty else { throw SyncError.invalidBundle("ZIP пуст") }

        // Support either flat layout or a single root directory prefix.
        let prefix: String
        if entries["manifest.json"] != nil {
            prefix = ""
        } else {
            let manifestPaths = entries.keys.filter { $0.hasSuffix("/manifest.json") }
            guard manifestPaths.count == 1, let found = manifestPaths.first else {
                throw SyncError.missingFile("manifest.json")
            }
            let candidate = String(found.dropLast("manifest.json".count))
            let components = candidate.split(separator: "/")
            guard components.count == 1 else { throw SyncError.invalidBundle("слишком глубокая вложенность manifest.json") }
            prefix = candidate
        }

        var relativeEntries: [String: Entry] = [:]
        var actualTotal = 0
        for (zipPath, entry) in entries {
            guard zipPath.hasPrefix(prefix) else { throw SyncError.unexpectedFile(zipPath) }
            let relative = String(zipPath.dropFirst(prefix.count))
            guard !relative.isEmpty else { throw SyncError.invalidBundle("пустой путь") }
            relativeEntries[relative] = entry
        }

        guard let manifestEntry = relativeEntries["manifest.json"] else { throw SyncError.missingFile("manifest.json") }
        let manifestData = try extract(archive: archive, entry: manifestEntry, relativePath: "manifest.json", remainingBudget: &actualTotal, limits: limits)
        let manifest: BundleManifest
        do {
            manifest = try CanonicalJSON.decode(BundleManifest.self, from: manifestData)
        } catch {
            throw SyncError.invalidManifest("не удалось разобрать JSON")
        }
        guard manifest.schemaVersion == BundleManifest.currentSchemaVersion else {
            throw SyncError.invalidManifest("неподдерживаемая schemaVersion \(manifest.schemaVersion)")
        }
        guard !manifest.subjectId.isEmpty, manifest.revision >= 1, !manifest.contentHash.isEmpty else {
            throw SyncError.invalidManifest("отсутствуют обязательные поля")
        }
        if let expected = expectedSubjectId, expected != manifest.subjectId {
            throw SyncError.invalidManifest("subjectId не совпадает с ожидаемым")
        }

        var expectedEntries: Set<String> = ["manifest.json"]
        var seenTopicIds = Set<String>()
        var seenAssetIds = Set<String>()
        var topics: [Topic] = []
        var assets: [AssetMeta] = []
        var assetData: [String: Data] = [:]

        for ref in manifest.topics {
            try Task.checkCancellation()
            guard isSafeRelativePath(ref.path), ref.path.hasPrefix("topics/") else {
                throw SyncError.invalidManifest("недопустимый путь темы \(ref.path)")
            }
            guard expectedEntries.insert(ref.path).inserted else {
                throw SyncError.invalidManifest("дублирующийся путь \(ref.path)")
            }
            guard seenTopicIds.insert(ref.id).inserted else {
                throw SyncError.invalidManifest("дублирующийся id темы \(ref.id)")
            }
            guard let entry = relativeEntries[ref.path] else { throw SyncError.missingFile(ref.path) }
            let data = try extract(archive: archive, entry: entry, relativePath: ref.path, expectedByteCount: ref.byteCount, expectedSHA256: ref.sha256, remainingBudget: &actualTotal, limits: limits)
            let topic: Topic
            do {
                topic = try CanonicalJSON.decode(Topic.self, from: data)
            } catch {
                throw SyncError.invalidBundle("не удалось разобрать тему \(ref.path)")
            }
            guard topic.id == ref.id, topic.ordinal == ref.ordinal else {
                throw SyncError.invalidBundle("метаданные темы не совпадают с манифестом: \(ref.path)")
            }
            topics.append(topic)
        }
        topics.sort { ($0.ordinal, $0.id) < ($1.ordinal, $1.id) }

        for ref in manifest.assets {
            try Task.checkCancellation()
            guard isSafeRelativePath(ref.path), ref.path.hasPrefix("assets/") else {
                throw SyncError.invalidManifest("недопустимый путь ассета \(ref.path)")
            }
            guard expectedEntries.insert(ref.path).inserted else {
                throw SyncError.invalidManifest("дублирующийся путь \(ref.path)")
            }
            guard seenAssetIds.insert(ref.id).inserted else {
                throw SyncError.invalidManifest("дублирующийся id ассета \(ref.id)")
            }
            guard let entry = relativeEntries[ref.path] else { throw SyncError.missingFile(ref.path) }
            let data = try extract(archive: archive, entry: entry, relativePath: ref.path, expectedByteCount: ref.byteCount, expectedSHA256: ref.sha256, remainingBudget: &actualTotal, limits: limits)
            guard data.sha256Hex == ref.sha256 else { throw SyncError.hashMismatch(ref.path) }
            var meta = ref.meta
            meta.byteCount = data.count
            assets.append(meta)
            assetData[meta.id] = data
        }
        assets.sort { $0.id < $1.id }

        let extras = Set(relativeEntries.keys).subtracting(expectedEntries)
        if let extra = extras.sorted().first {
            throw SyncError.unexpectedFile(extra)
        }

        let snapshot = SubjectSnapshot(subject: manifest.subject, topics: topics, assets: assets)
        return ValidatedBundle(manifest: manifest, snapshot: snapshot, assetData: assetData)
    }

    private static func extract(
        archive: Archive,
        entry: Entry,
        relativePath: String,
        expectedByteCount: Int? = nil,
        expectedSHA256: String? = nil,
        remainingBudget: inout Int,
        limits: SyncLimits
    ) throws -> Data {
        var data = Data()
        let declared = Int(entry.uncompressedSize)
        data.reserveCapacity(min(declared, 4 * 1024 * 1024))
        do {
            _ = try archive.extract(entry, skipCRC32: false) { chunk in
                if data.count + chunk.count > limits.maxSingleFileBytes {
                    throw SyncError.limitExceeded("распакованный файл \(relativePath)")
                }
                if remainingBudget + data.count + chunk.count > limits.maxUncompressedBytes {
                    throw SyncError.limitExceeded("распакованный размер бандла")
                }
                data.append(chunk)
            }
        } catch let error as SyncError {
            throw error
        } catch {
            throw SyncError.invalidBundle("не удалось распаковать \(relativePath)")
        }
        remainingBudget += data.count
        if let expectedByteCount, data.count != expectedByteCount {
            throw SyncError.hashMismatch("\(relativePath) (размер)")
        }
        if let expectedSHA256, data.sha256Hex != expectedSHA256 {
            throw SyncError.hashMismatch(relativePath)
        }
        return data
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        if path.isEmpty || path.hasPrefix("/") || path.contains("\\") || path.contains("\0") { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Lightweight manifest lookup used to build error/stale acknowledgements.
    public static func peekManifest(bundleURL: URL) throws -> BundleManifest {
        let archive = try Archive(url: bundleURL, accessMode: .read)
        for entry in archive where entry.type == .file {
            let path = entry.path
            if path == "manifest.json" || path.hasSuffix("/manifest.json") {
                if entry.uncompressedSize > UInt64(4 * 1024 * 1024) {
                    throw SyncError.limitExceeded("manifest.json")
                }
                var data = Data()
                _ = try archive.extract(entry, skipCRC32: false) { chunk in
                    if data.count + chunk.count > 4 * 1024 * 1024 {
                        throw SyncError.limitExceeded("manifest.json")
                    }
                    data.append(chunk)
                }
                do {
                    return try CanonicalJSON.decode(BundleManifest.self, from: data)
                } catch {
                    throw SyncError.invalidManifest("не удалось разобрать JSON")
                }
            }
        }
        throw SyncError.missingFile("manifest.json")
    }
}
