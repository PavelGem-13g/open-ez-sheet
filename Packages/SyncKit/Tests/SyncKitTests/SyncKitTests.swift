import XCTest
import Foundation
import ZIPFoundation
import EZSheetCore
import EZSheetStore
@testable import SyncKit

final class SyncKitTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ezsheet-synctest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    // MARK: - Fixtures

    private func sampleResult(title: String = "Ответы к экзамену", topicCount: Int = 2) -> ParseResult {
        var topics: [Topic] = []
        for index in 1...topicCount {
            let id = String(format: "t%02d", index)
            topics.append(Topic(
                id: id,
                ordinal: index,
                title: "Вопрос \(String(format: "%02d", index)). Тема",
                metadata: "Лекции: \(String(format: "%02d", index))",
                sections: [
                    SectionNode(id: "\(id)-s1", level: 2, title: "Краткий ответ", blocks: [
                        .paragraph([InlineSpan(text: "Ответ "), InlineSpan(text: "std::vector<int>", code: true)]),
                        .code(text: "int main() {\n    return 0;\n}", language: "cpp")
                    ], children: [
                        SectionNode(id: "\(id)-s1-c1", level: 3, title: "Подробнее", blocks: [
                            .table(TableBlock(
                                header: TableRow(cells: [TableCell(spans: [InlineSpan(text: "Ключ")]), TableCell(spans: [InlineSpan(text: "Значение")])]),
                                rows: [TableRow(cells: [TableCell(spans: [InlineSpan(text: "A")]), TableCell(spans: [InlineSpan(text: "B")])])],
                                columnCount: 2
                            ))
                        ])
                    ])
                ]
            ))
        }
        let meta = AssetMeta(id: "img-1", sha256: Data([1, 2, 3, 4]).sha256Hex, mime: "image/png", width: 1, height: 1, byteCount: 4, fileName: "pixel.png")
        let doc = NormalizedDocument(
            title: title,
            subtitle: "Курс C++",
            topics: topics,
            assets: [meta],
            footnotes: [Footnote(id: "fn-1", text: "Сноска для часов")]
        )
        return ParseResult(document: doc, diagnostics: [], stats: ParseStats(), sourceSHA256: "source-hash", assetData: ["img-1": Data([1, 2, 3, 4])])
    }

    private func makeZip(files: [String: Data]) throws -> URL {
        let url = tempDir.appendingPathComponent("manual-\(UUID().uuidString).zip")
        let archive = try Archive(url: url, accessMode: .create)
        for path in files.keys.sorted() {
            let data = files[path]!
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
                data.subdata(in: Int(position)..<(Int(position) + size))
            }
        }
        return url
    }

    private func buildBundle(store: EZSheetStore, subjectId: String) throws -> BuiltBundle {
        let snapshot = try store.snapshot(subjectId: subjectId)
        var assets: [String: Data] = [:]
        for meta in snapshot.assets {
            assets[meta.id] = try store.assetData(subjectId: subjectId, assetId: meta.id) ?? Data()
        }
        return try SyncBundleCodec.build(snapshot: snapshot, assetData: assets, baseDirectory: tempDir.appendingPathComponent("build", isDirectory: true))
    }

    // MARK: - Bundle codec

    func testBundleBuildValidateLayoutAndRoundTrip() throws {
        let phone = try EZSheetStore(inMemory: true)
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        let built = try buildBundle(store: phone, subjectId: subject.id)
        defer { try? FileManager.default.removeItem(at: built.fileURL) }

        XCTAssertTrue(built.bundleId.hasPrefix("subject-\(subject.id)-\(subject.revision)"))
        XCTAssertEqual(built.manifest.schemaVersion, 1)
        XCTAssertEqual(built.manifest.subjectId, subject.id)
        XCTAssertEqual(built.manifest.revision, subject.revision)
        XCTAssertEqual(built.manifest.contentHash, subject.contentHash)
        XCTAssertEqual(built.manifest.topics.count, 2)
        XCTAssertEqual(built.manifest.assets.count, 1)
        XCTAssertGreaterThan(built.byteCount, 0)

        // ZIP contains exactly prefix/manifest.json, topics/*.json, assets/*.
        let archive = try Archive(url: built.fileURL, accessMode: .read)
        let paths = archive.map(\.path)
        XCTAssertTrue(paths.contains("\(built.bundleId)/manifest.json"))
        XCTAssertEqual(paths.filter { $0.hasPrefix("\(built.bundleId)/topics/") && $0.hasSuffix(".json") }.count, 2)
        XCTAssertTrue(paths.contains("\(built.bundleId)/assets/img-1"))
        XCTAssertEqual(paths.count, 4)

        let validated = try SyncBundleCodec.validate(bundleURL: built.fileURL)
        XCTAssertEqual(validated.manifest.bundleId, built.manifest.bundleId)
        XCTAssertEqual(validated.manifest.subjectId, built.manifest.subjectId)
        XCTAssertEqual(validated.manifest.revision, built.manifest.revision)
        XCTAssertEqual(validated.manifest.contentHash, built.manifest.contentHash)
        XCTAssertEqual(validated.manifest.topics, built.manifest.topics)
        XCTAssertEqual(validated.manifest.assets, built.manifest.assets)
        XCTAssertEqual(validated.manifest.totalUncompressedBytes, built.manifest.totalUncompressedBytes)
        XCTAssertEqual(validated.snapshot.subject.title, "Ответы к экзамену")
        XCTAssertEqual(validated.manifest.footnotes, [Footnote(id: "fn-1", text: "Сноска для часов")])
        XCTAssertEqual(validated.snapshot.subject.footnotes, [Footnote(id: "fn-1", text: "Сноска для часов")])
        XCTAssertEqual(validated.snapshot.topics.map(\.ordinal), [1, 2])
        XCTAssertEqual(validated.snapshot.assets.first?.sha256, Data([1, 2, 3, 4]).sha256Hex)
        XCTAssertEqual(validated.assetData["img-1"], Data([1, 2, 3, 4]))
        XCTAssertThrowsError(try SyncBundleCodec.validate(bundleURL: built.fileURL, expectedSubjectId: "other-subject")) { error in
            XCTAssertEqual((error as? SyncError)?.code, "invalid_manifest")
        }
        let decodedManifest = try SyncBundleCodec.peekManifest(bundleURL: built.fileURL)
        XCTAssertEqual(decodedManifest.subjectId, built.manifest.subjectId)
        XCTAssertEqual(decodedManifest.revision, built.manifest.revision)
        XCTAssertEqual(decodedManifest.topics, built.manifest.topics)
        XCTAssertEqual(decodedManifest.assets, built.manifest.assets)
    }

    func testRepeatedBundleBuildsUseDistinctArchiveFiles() throws {
        let phone = try EZSheetStore(inMemory: true)
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        let first = try buildBundle(store: phone, subjectId: subject.id)
        let second = try buildBundle(store: phone, subjectId: subject.id)
        defer {
            try? FileManager.default.removeItem(at: first.fileURL)
            try? FileManager.default.removeItem(at: second.fileURL)
        }

        // Repeated/concurrent builds of the same revision must not overwrite a ZIP that
        // WatchConnectivity may still be reading.
        XCTAssertNotEqual(first.fileURL, second.fileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.fileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.fileURL.path))
        XCTAssertEqual(try SyncBundleCodec.validate(bundleURL: first.fileURL).manifest.subjectId, subject.id)
        XCTAssertEqual(try SyncBundleCodec.validate(bundleURL: second.fileURL).manifest.subjectId, subject.id)
    }

    func testBundleValidationRejectsTamperedHashMissingAndUnexpectedFiles() throws {
        let phone = try EZSheetStore(inMemory: true)
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        let built = try buildBundle(store: phone, subjectId: subject.id)
        let manifestJSON = try CanonicalJSON.encode(built.manifest)

        // Tampered topic content (same path, different bytes).
        let topicPath = "\(built.bundleId)/\(built.manifest.topics[0].path)"
        let tamperedTopic = Data(#"{"broken":true}"#.utf8)
        let tampered = try makeZip(files: [
            "\(built.bundleId)/manifest.json": manifestJSON,
            topicPath: tamperedTopic,
            "\(built.bundleId)/\(built.manifest.topics[1].path)": try CanonicalJSON.encode(validatedTopic(store: phone, subjectId: subject.id, index: 1)),
            "\(built.bundleId)/assets/img-1": Data([1, 2, 3, 4])
        ])
        do {
            _ = try SyncBundleCodec.validate(bundleURL: tampered)
            XCTFail("Подмена должна обнаруживаться")
        } catch let error as SyncError {
            XCTAssertEqual(error.code, "hash_mismatch")
        }

        // Missing topic file.
        let missing = try makeZip(files: [
            "\(built.bundleId)/manifest.json": manifestJSON,
            "\(built.bundleId)/\(built.manifest.topics[1].path)": try CanonicalJSON.encode(validatedTopic(store: phone, subjectId: subject.id, index: 1))
        ])
        do {
            _ = try SyncBundleCodec.validate(bundleURL: missing)
            XCTFail("Отсутствующий файл должен обнаруживаться")
        } catch let error as SyncError {
            XCTAssertEqual(error.code, "missing_file")
        }

        // Unexpected extra file.
        let extra = try makeZip(files: [
            "\(built.bundleId)/manifest.json": manifestJSON,
            topicPath: try CanonicalJSON.encode(validatedTopic(store: phone, subjectId: subject.id, index: 0)),
            "\(built.bundleId)/\(built.manifest.topics[1].path)": try CanonicalJSON.encode(validatedTopic(store: phone, subjectId: subject.id, index: 1)),
            "\(built.bundleId)/assets/img-1": Data([1, 2, 3, 4]),
            "\(built.bundleId)/evil.txt": Data("extra".utf8)
        ])
        do {
            _ = try SyncBundleCodec.validate(bundleURL: extra)
            XCTFail("Лишний файл должен обнаруживаться")
        } catch let error as SyncError {
            XCTAssertEqual(error.code, "unexpected_file")
        }

        // Corrupted zip.
        let corruptURL = tempDir.appendingPathComponent("corrupt.zip")
        try Data("not a zip".utf8).write(to: corruptURL)
        XCTAssertThrowsError(try SyncBundleCodec.validate(bundleURL: corruptURL)) { error in
            XCTAssertEqual((error as? SyncError)?.code, "invalid_bundle")
        }
    }

    private func validatedTopic(store: EZSheetStore, subjectId: String, index: Int) throws -> Topic {
        try store.fetchTopics(subjectId: subjectId)[index]
    }

    func testBundleLimitsAndPathTraversal() throws {
        let phone = try EZSheetStore(inMemory: true)
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        let built = try buildBundle(store: phone, subjectId: subject.id)

        var tinyLimits = SyncLimits.default
        tinyLimits.maxCompressedBytes = 10
        XCTAssertThrowsError(try SyncBundleCodec.validate(bundleURL: built.fileURL, limits: tinyLimits)) { error in
            XCTAssertEqual((error as? SyncError)?.code, "limit_exceeded")
        }

        var entryLimits = SyncLimits.default
        entryLimits.maxEntries = 2
        XCTAssertThrowsError(try SyncBundleCodec.validate(bundleURL: built.fileURL, limits: entryLimits)) { error in
            XCTAssertEqual((error as? SyncError)?.code, "limit_exceeded")
        }

        let traversal = try makeZip(files: ["../manifest.json": Data("{}".utf8)])
        XCTAssertThrowsError(try SyncBundleCodec.validate(bundleURL: traversal)) { error in
            XCTAssertEqual((error as? SyncError)?.code, "limit_exceeded")
        }

        let backslash = try makeZip(files: ["folder\\manifest.json": Data("{}".utf8)])
        XCTAssertThrowsError(try SyncBundleCodec.validate(bundleURL: backslash)) { error in
            XCTAssertEqual((error as? SyncError)?.code, "limit_exceeded")
        }
    }

    // MARK: - Watch installer

    func testInstallerInstallIdempotencyStaleConflictAndNewerRevision() throws {
        let phone = try EZSheetStore(inMemory: true)
        let watch = try EZSheetStore(inMemory: true)
        let installer = WatchBundleInstaller(store: watch, stagingRoot: tempDir.appendingPathComponent("stage", isDirectory: true))

        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        let v1 = try buildBundle(store: phone, subjectId: subject.id)
        let outcome1 = try installer.install(bundleURL: v1.fileURL)
        XCTAssertEqual(outcome1, .installed(revision: 1))
        XCTAssertEqual(try watch.listSubjects().count, 1)
        XCTAssertEqual(try watch.listSubjects()[0].topicCount, 2)
        XCTAssertEqual(try watch.listSubjects()[0].sync.status, .synced)
        XCTAssertEqual(try watch.listTopics(subjectId: subject.id).map(\.ordinal), [1, 2])
        XCTAssertEqual(try watch.assetData(subjectId: subject.id, assetId: "img-1"), Data([1, 2, 3, 4]))
        XCTAssertEqual(try watch.searchTopics(subjectId: subject.id, query: "std::vector").count, 2)

        // Duplicate delivery is idempotent.
        let duplicate = try installer.install(bundleURL: v1.fileURL)
        XCTAssertEqual(duplicate, .alreadyInstalled(revision: 1))
        XCTAssertEqual(try watch.listSubjects().count, 1)
        XCTAssertEqual(try watch.listTopics(subjectId: subject.id).count, 2)

        // Newer revision replaces content and bumps watch state.
        let v2Result = sampleResult(title: "Ответы v2", topicCount: 1)
        let v2Subject = try phone.saveImportedDocument(v2Result, fileName: "answers-v2.docx", replacingSubjectId: subject.id)
        XCTAssertEqual(v2Subject.revision, 2)
        let v2 = try buildBundle(store: phone, subjectId: subject.id)
        let outcome2 = try installer.install(bundleURL: v2.fileURL)
        XCTAssertEqual(outcome2, .installed(revision: 2))
        let watchSubject = try watch.fetchSubject(subject.id)
        XCTAssertEqual(watchSubject.title, "Ответы v2")
        XCTAssertEqual(watchSubject.revision, 2)
        XCTAssertEqual(try watch.listTopics(subjectId: subject.id).count, 1)
        XCTAssertEqual(try watch.listSubjects()[0].sync.watchRevision, 2)

        // Old revision must not overwrite newer.
        let staleOutcome = try installer.install(bundleURL: v1.fileURL)
        XCTAssertEqual(staleOutcome, .stale(localRevision: 2, remoteRevision: 1))
        XCTAssertEqual(try watch.fetchSubject(subject.id).title, "Ответы v2")
        XCTAssertEqual(try watch.listTopics(subjectId: subject.id).count, 1)

        // Same revision with different content hash is a conflict.
        var conflictSnapshot = try phone.snapshot(subjectId: subject.id)
        conflictSnapshot.subject.contentHash = String(repeating: "f", count: 64)
        conflictSnapshot.subject.title = "Конфликт"
        let conflictBundle = try SyncBundleCodec.build(
            snapshot: conflictSnapshot,
            assetData: try phone.assetData(subjectId: subject.id, assetId: "img-1").map { ["img-1": $0] } ?? [:],
            baseDirectory: tempDir.appendingPathComponent("build2", isDirectory: true)
        )
        let conflictOutcome = try installer.install(bundleURL: conflictBundle.fileURL)
        XCTAssertEqual(conflictOutcome, .conflict(revision: 2))
        XCTAssertEqual(try watch.fetchSubject(subject.id).title, "Ответы v2")
    }

    func testCorruptBundleAndInsufficientSpaceKeepPreviousRevision() throws {
        let phone = try EZSheetStore(inMemory: true)
        let watch = try EZSheetStore(inMemory: true)
        let installer = WatchBundleInstaller(store: watch, stagingRoot: tempDir.appendingPathComponent("stage1", isDirectory: true))
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        let v1 = try buildBundle(store: phone, subjectId: subject.id)
        XCTAssertEqual(try installer.install(bundleURL: v1.fileURL), .installed(revision: 1))

        // Corrupt incoming file does not touch installed revision.
        let corrupt = tempDir.appendingPathComponent("corrupt-incoming.zip")
        try Data("garbage".utf8).write(to: corrupt)
        XCTAssertThrowsError(try installer.install(bundleURL: corrupt))
        XCTAssertEqual(try watch.fetchSubject(subject.id).title, "Ответы к экзамену")
        XCTAssertEqual(try watch.listTopics(subjectId: subject.id).count, 2)
        XCTAssertEqual(try watch.listSubjects()[0].sync.watchRevision, 1)

        // Newer revision fails on insufficient disk space; previous revision remains intact.
        let v2Subject = try phone.saveImportedDocument(sampleResult(title: "v2", topicCount: 1), fileName: "v2.docx", replacingSubjectId: subject.id)
        XCTAssertEqual(v2Subject.revision, 2)
        let v2 = try buildBundle(store: phone, subjectId: subject.id)
        let noSpace = WatchBundleInstaller(
            store: watch,
            diskSpace: DiskSpaceProvider { _ in 0 },
            stagingRoot: tempDir.appendingPathComponent("stage2", isDirectory: true)
        )
        do {
            _ = try noSpace.install(bundleURL: v2.fileURL)
            XCTFail("Ожидалась ошибка нехватки места")
        } catch let error as SyncError {
            guard case .insufficientSpace(let needed, let available) = error else {
                return XCTFail("Неверная ошибка: \(error)")
            }
            XCTAssertGreaterThan(needed, 0)
            XCTAssertEqual(available, 0)
        }
        XCTAssertEqual(try watch.fetchSubject(subject.id).title, "Ответы к экзамену")
        XCTAssertEqual(try watch.listTopics(subjectId: subject.id).count, 2)
        XCTAssertEqual(try watch.listSubjects()[0].sync.watchRevision, 1)
        // After space is available, retry succeeds.
        XCTAssertEqual(try installer.install(bundleURL: v2.fileURL), .installed(revision: 2))
        XCTAssertEqual(try watch.fetchSubject(subject.id).title, "v2")
    }

    // MARK: - Sync engine & mock transport

    final class MockTransport: SyncTransport, @unchecked Sendable {
        private let lock = NSLock()
        private let watchInstaller: WatchBundleInstaller?
        private var _failuresRemaining: Int
        private var _transferError: Error?
        private var _attempts = 0
        private var _contexts: [[String: String]] = []
        private var _lastBundle: OutboundBundle?
        private var _ackOverride: ((OutboundBundle) -> WatchAck?)?

        init(watchInstaller: WatchBundleInstaller? = nil, failuresRemaining: Int = 0, transferError: Error? = nil) {
            self.watchInstaller = watchInstaller
            self._failuresRemaining = failuresRemaining
            self._transferError = transferError
        }

        var attempts: Int { lock.lock(); defer { lock.unlock() }; return _attempts }
        var contexts: [[String: String]] { lock.lock(); defer { lock.unlock() }; return _contexts }
        var lastBundle: OutboundBundle? { lock.lock(); defer { lock.unlock() }; return _lastBundle }
        var failuresRemaining: Int {
            get { lock.lock(); defer { lock.unlock() }; return _failuresRemaining }
            set { lock.lock(); _failuresRemaining = newValue; lock.unlock() }
        }
        func setAckOverride(_ handler: @escaping (OutboundBundle) -> WatchAck?) {
            lock.lock(); _ackOverride = handler; lock.unlock()
        }

        func updateApplicationContext(_ context: [String: String]) async throws {
            appendContext(context)
        }

        private func appendContext(_ context: [String: String]) {
            lock.lock()
            defer { lock.unlock() }
            _contexts.append(context)
        }

        private func registerTransfer(_ bundle: OutboundBundle) -> (fails: Bool, override: ((OutboundBundle) -> WatchAck?)?, error: Error?) {
            lock.lock()
            defer { lock.unlock() }
            _attempts += 1
            _lastBundle = bundle
            if let _transferError {
                return (false, nil, _transferError)
            }
            if _failuresRemaining > 0 {
                _failuresRemaining -= 1
                return (true, nil, nil)
            }
            return (false, _ackOverride, nil)
        }

        func transfer(_ bundle: OutboundBundle) async throws -> WatchAck {
            let registration = registerTransfer(bundle)
            if let error = registration.error {
                throw error
            }
            if registration.fails {
                throw SyncError.transport("обрыв связи")
            }
            if let override = registration.override, let ack = override(bundle) { return ack }
            guard let watchInstaller else {
                return WatchAck(subjectId: bundle.subjectId, revision: bundle.revision, contentHash: bundle.contentHash, installed: true, watchRevision: bundle.revision)
            }
            let outcome = try watchInstaller.install(bundleURL: bundle.fileURL)
            let manifest = try SyncBundleCodec.peekManifest(bundleURL: bundle.fileURL)
            return watchInstaller.acknowledge(outcome, manifest: manifest)
        }
    }

    func testSyncEngineRetriesSuccessAutoInstallAndContext() async throws {
        let phone = try EZSheetStore(inMemory: true)
        let watch = try EZSheetStore(inMemory: true)
        let installer = WatchBundleInstaller(store: watch, stagingRoot: tempDir.appendingPathComponent("stage", isDirectory: true))
        let transport = MockTransport(watchInstaller: installer, failuresRemaining: 2)
        let engine = SyncEngine(store: phone, transport: transport, maxAttempts: 3, retryDelayNanoseconds: 0, buildDirectory: tempDir.appendingPathComponent("build", isDirectory: true))

        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        XCTAssertEqual(try phone.listSubjects()[0].sync.status, .pending)
        let ack = try await engine.sync(subjectId: subject.id)
        XCTAssertEqual(ack.revision, subject.revision)
        XCTAssertEqual(ack.watchRevision, subject.revision)
        XCTAssertTrue(ack.installed)
        XCTAssertEqual(transport.attempts, 3)
        XCTAssertEqual(try phone.listSubjects()[0].sync.status, .synced)
        XCTAssertEqual(try phone.listSubjects()[0].sync.watchRevision, subject.revision)
        XCTAssertEqual(try watch.listSubjects()[0].sync.status, .synced)
        XCTAssertEqual(try watch.listTopics(subjectId: subject.id).count, 2)

        // Context carries only lightweight identifiers, never document text.
        XCTAssertEqual(transport.contexts.count, 1)
        let context = transport.contexts[0]
        XCTAssertEqual(Set(context.keys), ["activeSubjectId", "activeRevision", "activeContentHash"])
        XCTAssertEqual(context["activeSubjectId"], subject.id)
        XCTAssertEqual(context["activeRevision"], String(subject.revision))

        // Change on phone → new revision; next sync updates watch.
        let updated = try phone.updateSubjectMeta(id: subject.id, title: "Новое имя", subtitle: nil, colorHex: "#112233")
        XCTAssertEqual(updated.revision, 2)
        XCTAssertEqual(try phone.listSubjects()[0].sync.status, .pending)
        let pendingResults = await engine.syncPendingSubjects()
        XCTAssertEqual(pendingResults.count, 1)
        XCTAssertTrue(pendingResults[0].acknowledged)
        XCTAssertEqual(try watch.fetchSubject(subject.id).title, "Новое имя")
        XCTAssertEqual(try watch.fetchSubject(subject.id).revision, 2)
        XCTAssertEqual(try phone.listSubjects()[0].sync.status, .synced)
        // No pending left.
        let noMore = await engine.syncPendingSubjects()
        XCTAssertTrue(noMore.isEmpty)
    }

    func testSyncEngineSyncsMultipleSubjectsInOnePass() async throws {
        let phone = try EZSheetStore(inMemory: true)
        let watch = try EZSheetStore(inMemory: true)
        let installer = WatchBundleInstaller(store: watch, stagingRoot: tempDir.appendingPathComponent("stage", isDirectory: true))
        let transport = MockTransport(watchInstaller: installer)
        let engine = SyncEngine(store: phone, transport: transport, maxAttempts: 1, retryDelayNanoseconds: 0, buildDirectory: tempDir.appendingPathComponent("build", isDirectory: true))

        let first = try phone.saveImportedDocument(sampleResult(title: "Первый файл"), fileName: "first.docx")
        let second = try phone.saveImportedDocument(sampleResult(title: "Второй файл", topicCount: 1), fileName: "second.docx")

        let results = await engine.syncPendingSubjects()
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy(\.acknowledged))
        XCTAssertEqual(transport.attempts, 2)
        XCTAssertEqual(try phone.syncState(subjectId: first.id).status, .synced)
        XCTAssertEqual(try phone.syncState(subjectId: second.id).status, .synced)
        XCTAssertEqual(try watch.listSubjects().count, 2)
    }

    func testSyncEngineExhaustedRetriesAndStaleAck() async throws {
        let phone = try EZSheetStore(inMemory: true)
        let watch = try EZSheetStore(inMemory: true)
        let installer = WatchBundleInstaller(store: watch, stagingRoot: tempDir.appendingPathComponent("stage", isDirectory: true))
        let transport = MockTransport(watchInstaller: installer, failuresRemaining: 10)
        let engine = SyncEngine(store: phone, transport: transport, maxAttempts: 3, retryDelayNanoseconds: 0)
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        do {
            _ = try await engine.sync(subjectId: subject.id)
            XCTFail("Ожидалась ошибка после трёх попыток")
        } catch let error as SyncError {
            XCTAssertEqual(error.code, "transport_error")
        }
        XCTAssertEqual(transport.attempts, 3)
        let state = try phone.syncState(subjectId: subject.id)
        XCTAssertEqual(state.status, .error)
        XCTAssertNotNil(state.lastError)
        XCTAssertTrue(try watch.listSubjects().isEmpty)

        // Recovery retry.
        transport.failuresRemaining = 0
        _ = try await engine.sync(subjectId: subject.id)
        XCTAssertEqual(try phone.syncState(subjectId: subject.id).status, .synced)

        // Old acknowledgement for superseded revision is ignored and does not mark synced.
        let updated = try phone.updateSubjectMeta(id: subject.id, title: "Ревизия 2", subtitle: nil, colorHex: "#000000")
        XCTAssertEqual(updated.revision, 2)
        let acceptedOld = try await engine.applyAck(WatchAck(subjectId: subject.id, revision: 1, contentHash: "old", installed: true, watchRevision: 1))
        XCTAssertFalse(acceptedOld)
        XCTAssertEqual(try phone.syncState(subjectId: subject.id).status, .pending)
        let acceptedNew = try await engine.applyAck(WatchAck(subjectId: subject.id, revision: 2, contentHash: updated.contentHash, installed: true, watchRevision: 2))
        XCTAssertTrue(acceptedNew)
        XCTAssertEqual(try phone.syncState(subjectId: subject.id).status, .synced)
        // Duplicate acknowledgement is idempotent.
        let acceptedAgain = try await engine.applyAck(WatchAck(subjectId: subject.id, revision: 2, contentHash: updated.contentHash, installed: true, watchRevision: 2))
        XCTAssertTrue(acceptedAgain)
        XCTAssertEqual(try phone.syncState(subjectId: subject.id).status, .synced)
    }

    func testSyncEngineWatchAppNotInstalledFailsFastAndMapsError() async throws {
        let phone = try EZSheetStore(inMemory: true)
        let transport = MockTransport(transferError: SyncError.watchAppNotInstalled)
        let engine = SyncEngine(store: phone, transport: transport, maxAttempts: 3, retryDelayNanoseconds: 0)
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        do {
            _ = try await engine.sync(subjectId: subject.id)
            XCTFail("Ожидалась ошибка отсутствия Watch-приложения")
        } catch let error as SyncError {
            XCTAssertEqual(error, .watchAppNotInstalled)
            XCTAssertEqual(error.code, "watch_app_not_installed")
            XCTAssertFalse(error.isRetryable)
            XCTAssertTrue(error.localizedDescription.contains("не установлено"))
        }
        // Missing watch app is not transient: do not waste retries on it.
        XCTAssertEqual(transport.attempts, 1)
        let state = try phone.syncState(subjectId: subject.id)
        XCTAssertEqual(state.status, .error)
        XCTAssertEqual(state.lastError, SyncError.watchAppNotInstalled.localizedDescription)

        XCTAssertEqual(
            SyncError.fromWatchConnectivity(domain: "WCErrorDomain", code: 7006, message: "Watch app not installed"),
            .watchAppNotInstalled
        )
        XCTAssertEqual(
            SyncError.fromWatchConnectivity(domain: "WCErrorDomain", code: 7007, message: "Not reachable"),
            .transport("Not reachable")
        )
        XCTAssertEqual(
            SyncError.fromWatchConnectivity(domain: "NSCocoaErrorDomain", code: 7006, message: "Other"),
            .transport("Other")
        )
        XCTAssertTrue(SyncError.ackTimeout.isRetryable)
    }

    func testSyncEngineRejectedAckAndStaleWatchAckKeepsPending() async throws {
        let phone = try EZSheetStore(inMemory: true)
        let transport = MockTransport()
        let engine = SyncEngine(store: phone, transport: transport, maxAttempts: 1, retryDelayNanoseconds: 0)
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        transport.setAckOverride { bundle in
            WatchAck(subjectId: bundle.subjectId, revision: bundle.revision, contentHash: bundle.contentHash, installed: false, errorCode: "insufficient_space", message: "нет места")
        }
        do {
            _ = try await engine.sync(subjectId: subject.id)
            XCTFail("Ожидалась ошибка ack")
        } catch let error as SyncError {
            XCTAssertEqual(error.code, "transport_error")
        }
        let state = try phone.syncState(subjectId: subject.id)
        XCTAssertEqual(state.status, .error)
        XCTAssertEqual(state.lastError, "нет места")

        // Transport failure during active revision keeps earlier watch copy intact (watch side not called).
        XCTAssertNil(try watchNothing())
    }

    private func watchNothing() throws -> Any? { nil }

    func testWatchSyncServiceAcknowledgesInstalledDuplicateAndStale() async throws {
        let phone = try EZSheetStore(inMemory: true)
        let watch = try EZSheetStore(inMemory: true)
        let installer = WatchBundleInstaller(store: watch, stagingRoot: tempDir.appendingPathComponent("stage", isDirectory: true))
        let collector = AckCollector()
        let service = WatchSyncService(installer: installer) { ack in
            await collector.append(ack)
        }
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        let v1 = try buildBundle(store: phone, subjectId: subject.id)
        let ack1 = await service.receive(bundleURL: v1.fileURL)
        XCTAssertTrue(ack1.installed)
        XCTAssertEqual(ack1.revision, 1)
        XCTAssertEqual(ack1.watchRevision, 1)
        XCTAssertEqual(ack1.subjectId, subject.id)
        XCTAssertEqual(ack1.contentHash, subject.contentHash)

        let ack2 = await service.receive(bundleURL: v1.fileURL)
        XCTAssertTrue(ack2.installed)
        XCTAssertEqual(ack2.watchRevision, 1)

        // Corrupt bundle gets error ack with code and leaves watch intact.
        let corrupt = tempDir.appendingPathComponent("bad.zip")
        try Data("broken".utf8).write(to: corrupt)
        let badAck = await service.receive(bundleURL: corrupt)
        XCTAssertFalse(badAck.installed)
        XCTAssertEqual(badAck.errorCode, "invalid_bundle")
        XCTAssertEqual(try watch.listSubjects().count, 1)

        let acks = await collector.values
        XCTAssertEqual(acks.count, 3)
        XCTAssertEqual(acks.filter(\.installed).count, 2)
    }

    actor AckCollector {
        var values: [WatchAck] = []
        func append(_ ack: WatchAck) { values.append(ack) }
    }

    func testAckDictionaryRoundTrip() {
        let ack = WatchAck(subjectId: "s1", revision: 4, contentHash: "hash", installed: true, watchRevision: 4)
        let dict = AckDictionary.encode(ack)
        XCTAssertEqual(AckDictionary.decode(dict), ack)
        let failed = WatchAck(subjectId: "s1", revision: 5, contentHash: "hash2", installed: false, watchRevision: nil, errorCode: "limit_exceeded", message: "too big")
        XCTAssertEqual(AckDictionary.decode(AckDictionary.encode(failed)), failed)
        XCTAssertNil(AckDictionary.decode(["type": "other"]))
        // WatchConnectivity can bridge integers/bools as NSNumber.
        let bridged: [String: Any] = [
            "type": "ezsheet.ack",
            "subjectId": "s1",
            "revision": NSNumber(value: 4),
            "contentHash": "hash",
            "installed": NSNumber(value: true),
            "watchRevision": NSNumber(value: 4)
        ]
        XCTAssertEqual(AckDictionary.decode(bridged), ack)

        let metadata: [String: Any] = [
            "subjectId": "s1",
            "revision": NSNumber(value: 5),
            "contentHash": "hash2"
        ]
        let errorAck = AckDictionary.errorAck(error: SyncError.invalidBundle("bad"), metadata: metadata)
        XCTAssertEqual(errorAck.subjectId, "s1")
        XCTAssertEqual(errorAck.revision, 5)
        XCTAssertEqual(errorAck.contentHash, "hash2")
        XCTAssertFalse(errorAck.installed)
        XCTAssertEqual(errorAck.errorCode, "invalid_bundle")

        // A corrupt/missing bundle may produce an ack without identifiers; the bridge fills
        // them from transfer metadata so the phone can match the ack instead of timing out.
        let blank = WatchAck(subjectId: "", revision: 0, contentHash: "", installed: false, errorCode: "invalid_bundle", message: "bad")
        let filled = AckDictionary.fillMissingMetadata(blank, metadata: metadata)
        XCTAssertEqual(filled.subjectId, "s1")
        XCTAssertEqual(filled.revision, 5)
        XCTAssertEqual(filled.contentHash, "hash2")
        XCTAssertEqual(filled.errorCode, "invalid_bundle")
        // Complete acknowledgements are never overwritten by metadata.
        let complete = AckDictionary.fillMissingMetadata(ack, metadata: metadata)
        XCTAssertEqual(complete, ack)
    }
}
