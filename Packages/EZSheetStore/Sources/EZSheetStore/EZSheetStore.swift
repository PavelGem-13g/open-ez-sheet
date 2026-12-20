import Foundation
import SQLite3
import EZSheetCore

public final class EZSheetStore: @unchecked Sendable {
    private let db: SQLiteDatabase
    private let lock = NSRecursiveLock()

    public init(url: URL) throws {
        db = try SQLiteDatabase(path: url.path)
        try migrate()
    }

    public init(inMemory: Bool = false) throws {
        if inMemory {
            db = try SQLiteDatabase(path: ":memory:")
        } else {
            let url = try Self.defaultURL()
            db = try SQLiteDatabase(path: url.path)
        }
        try migrate()
    }

    public static func defaultURL() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("OpenEZSheet", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("store.sqlite3")
    }

    public func close() { withLock { db.close() } }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: - Migrations

    private func migrate() throws {
        let version = try db.query("PRAGMA user_version;") { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
        if version < 1 {
            try db.execute("""
            CREATE TABLE IF NOT EXISTS subjects (
                id TEXT PRIMARY KEY NOT NULL,
                title TEXT NOT NULL,
                subtitle TEXT,
                color_hex TEXT NOT NULL DEFAULT '#2F6FED',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                revision INTEGER NOT NULL DEFAULT 1,
                content_hash TEXT NOT NULL DEFAULT ''
            );
            CREATE TABLE IF NOT EXISTS topics (
                id TEXT PRIMARY KEY NOT NULL,
                subject_id TEXT NOT NULL REFERENCES subjects(id) ON DELETE CASCADE,
                ordinal INTEGER NOT NULL,
                title TEXT NOT NULL,
                metadata TEXT,
                is_manual INTEGER NOT NULL DEFAULT 0,
                payload BLOB NOT NULL,
                plain_text TEXT NOT NULL DEFAULT '',
                title_norm TEXT NOT NULL DEFAULT '',
                search_text TEXT NOT NULL DEFAULT '',
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_topics_subject ON topics(subject_id, ordinal);
            CREATE TABLE IF NOT EXISTS assets (
                subject_id TEXT NOT NULL REFERENCES subjects(id) ON DELETE CASCADE,
                id TEXT NOT NULL,
                sha256 TEXT NOT NULL,
                mime TEXT NOT NULL,
                width INTEGER,
                height INTEGER,
                byte_count INTEGER NOT NULL,
                file_name TEXT,
                data BLOB NOT NULL,
                PRIMARY KEY (subject_id, id)
            );
            CREATE TABLE IF NOT EXISTS imports (
                id TEXT PRIMARY KEY NOT NULL,
                subject_id TEXT NOT NULL REFERENCES subjects(id) ON DELETE CASCADE,
                file_name TEXT NOT NULL,
                source_sha256 TEXT NOT NULL,
                parser_version TEXT NOT NULL,
                imported_at REAL NOT NULL,
                stats_json TEXT NOT NULL,
                diagnostics_json TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_imports_hash ON imports(source_sha256);
            CREATE INDEX IF NOT EXISTS idx_imports_name ON imports(file_name);
            CREATE TABLE IF NOT EXISTS watch_sync (
                subject_id TEXT PRIMARY KEY NOT NULL REFERENCES subjects(id) ON DELETE CASCADE,
                watch_revision INTEGER,
                remote_revision INTEGER,
                status TEXT NOT NULL DEFAULT 'not_synced',
                last_synced_at REAL,
                last_error TEXT
            );
            CREATE VIRTUAL TABLE IF NOT EXISTS topic_search USING fts5(
                subject_id UNINDEXED,
                topic_id UNINDEXED,
                title,
                body,
                tokenize = 'unicode61 remove_diacritics 2'
            );
            PRAGMA user_version = 1;
            """)
        }
        if version < 2 {
            let columns = try db.query("PRAGMA table_info(subjects);") { $0.text(1) ?? "" }
            if !columns.contains("footnotes_json") {
                try db.execute("ALTER TABLE subjects ADD COLUMN footnotes_json TEXT NOT NULL DEFAULT '[]';")
            }
            try db.execute("PRAGMA user_version = 2;")
        }
    }

    // MARK: - Helpers

    private func date(_ value: Double) -> Date { Date(timeIntervalSince1970: value) }

    private func formatDiagnosticJSON(_ diagnostics: [Diagnostic]) -> String? {
        (try? CanonicalJSON.string(diagnostics))
    }

    private func subjectFromRow(_ row: OpaquePointer) -> Subject {
        let footnotesJSON = row.text(8) ?? "[]"
        let footnotes = (try? CanonicalJSON.decode([Footnote].self, from: Data(footnotesJSON.utf8))) ?? []
        return Subject(
            id: row.text(0) ?? "",
            title: row.text(1) ?? "",
            subtitle: row.text(2),
            colorHex: row.text(3) ?? "#2F6FED",
            createdAt: date(row.double(4) ?? 0),
            updatedAt: date(row.double(5) ?? 0),
            revision: row.int(6) ?? 1,
            contentHash: row.text(7) ?? "",
            footnotes: footnotes
        )
    }

    private func fetchSubjectUnsafe(_ id: String) throws -> Subject {
        let rows = try db.query(
            "SELECT id, title, subtitle, color_hex, created_at, updated_at, revision, content_hash, footnotes_json FROM subjects WHERE id = ?;",
            [id],
            map: subjectFromRow
        )
        guard let subject = rows.first else { throw StoreError.notFound("предмет \(id)") }
        return subject
    }

    private func syncStateUnsafe(_ subjectId: String) throws -> WatchSyncState {
        let rows = try db.query(
            "SELECT subject_id, watch_revision, remote_revision, status, last_synced_at, last_error FROM watch_sync WHERE subject_id = ?;",
            [subjectId]
        ) { row in
            WatchSyncState(
                subjectId: row.text(0) ?? subjectId,
                watchRevision: row.int(1),
                remoteRevision: row.int(2),
                status: SyncStatus(rawValue: row.text(3) ?? "") ?? .notSynced,
                lastSyncedAt: row.double(4).map(date),
                lastError: row.text(5)
            )
        }
        return rows.first ?? WatchSyncState(subjectId: subjectId)
    }

    private func touchSubjectUnsafe(_ subjectId: String, now: Date = Date()) throws {
        let subject = try fetchSubjectUnsafe(subjectId)
        let topicRows = try db.query("SELECT id, payload FROM topics WHERE subject_id = ? ORDER BY id;", [subjectId]) { row in
            "\(row.text(0) ?? "")|\((row.data(1) ?? Data()).sha256Hex)"
        }
        let assetRows = try db.query("SELECT id, sha256 FROM assets WHERE subject_id = ? ORDER BY id;", [subjectId]) { row in
            "\(row.text(0) ?? "")|\(row.text(1) ?? "")"
        }
        let footnotesJSON = (try? CanonicalJSON.string(subject.footnotes)) ?? "[]"
        var parts: [String] = [
            "S|\(subject.title)|\(subject.subtitle ?? "")|\(subject.colorHex)|\(footnotesJSON)"
        ]
        parts.append(contentsOf: topicRows.map { "T|\($0)" })
        parts.append(contentsOf: assetRows.map { "A|\($0)" })
        let hash = parts.joined(separator: "\n").sha256Hex
        let revision = subject.revision + 1
        try db.execute(
            "UPDATE subjects SET updated_at = ?, revision = ?, content_hash = ? WHERE id = ?;",
            [now.timeIntervalSince1970, revision, hash, subjectId]
        )
        try db.execute("""
        INSERT INTO watch_sync(subject_id, watch_revision, remote_revision, status, last_synced_at, last_error)
        VALUES(?, NULL, ?, 'pending', NULL, NULL)
        ON CONFLICT(subject_id) DO UPDATE SET
            remote_revision = excluded.remote_revision,
            status = 'pending',
            last_error = NULL;
        """, [subjectId, revision])
    }

    private func remapTopic(_ source: Topic, topicId: String) -> Topic {
        var counter = 0
        func remap(_ section: SectionNode) -> SectionNode {
            counter += 1
            let id = "\(topicId)-s\(counter)"
            return SectionNode(
                id: id,
                level: section.level,
                title: section.title,
                blocks: section.blocks,
                children: section.children.map(remap)
            )
        }
        return Topic(
            id: topicId,
            ordinal: source.ordinal,
            title: source.title,
            metadata: source.metadata,
            sections: source.sections.map(remap),
            isManual: source.isManual
        )
    }

    private func insertTopicRowUnsafe(_ topic: Topic, subjectId: String, now: Date) throws {
        let payload = try CanonicalJSON.encode(topic)
        let plain = topic.searchText
        let titleNorm = topic.title.normalizedForSearch()
        let searchNorm = plain.normalizedForSearch()
        try db.execute("""
        INSERT INTO topics(id, subject_id, ordinal, title, metadata, is_manual, payload, plain_text, title_norm, search_text, updated_at)
        VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """, [
            topic.id, subjectId, topic.ordinal, topic.title, topic.metadata,
            topic.isManual ? 1 : 0, payload, plain, titleNorm, searchNorm, now.timeIntervalSince1970
        ])
        try db.execute(
            "INSERT INTO topic_search(subject_id, topic_id, title, body) VALUES(?, ?, ?, ?);",
            [subjectId, topic.id, titleNorm, searchNorm]
        )
    }

    private func deleteTopicRowsUnsafe(_ topicId: String, subjectId: String) throws {
        try db.execute("DELETE FROM topic_search WHERE topic_id = ?;", [topicId])
        try db.execute("DELETE FROM topics WHERE id = ?;", [topicId])
    }

    // MARK: - Subjects

    public func listSubjects(search: String? = nil) throws -> [SubjectSummary] {
        try withLock {
            let normalizedQuery = search?.trimmed.isEmpty == false ? search!.normalizedForSearch() : nil
            var rows = try db.query("""
            SELECT s.id, s.title, s.subtitle, s.color_hex, s.created_at, s.updated_at, s.revision, s.content_hash, s.footnotes_json,
                   (SELECT COUNT(*) FROM topics t WHERE t.subject_id = s.id),
                   w.watch_revision, w.remote_revision, w.status, w.last_synced_at, w.last_error
            FROM subjects s
            LEFT JOIN watch_sync w ON w.subject_id = s.id
            ORDER BY s.updated_at DESC, s.title COLLATE NOCASE ASC;
            """) { row -> SubjectSummary in
                let subject = subjectFromRow(row)
                let count = row.int(9) ?? 0
                let sync = WatchSyncState(
                    subjectId: subject.id,
                    watchRevision: row.int(10),
                    remoteRevision: row.int(11),
                    status: SyncStatus(rawValue: row.text(12) ?? "") ?? .notSynced,
                    lastSyncedAt: row.double(13).map(date),
                    lastError: row.text(14)
                )
                return SubjectSummary(subject: subject, topicCount: count, sync: sync)
            }
            if let q = normalizedQuery {
                rows = rows.filter {
                    $0.subject.title.normalizedForSearch().contains(q) ||
                    ($0.subject.subtitle ?? "").normalizedForSearch().contains(q)
                }
            }
            return rows
        }
    }

    public func fetchSubject(_ id: String) throws -> Subject {
        try withLock { try fetchSubjectUnsafe(id) }
    }

    @discardableResult
    public func createSubject(title: String, subtitle: String? = nil, colorHex: String = "#2F6FED", now: Date = Date()) throws -> Subject {
        let cleanTitle = title.trimmed
        guard !cleanTitle.isEmpty else { throw StoreError.invalidInput(EZL("Название предмета не может быть пустым.")) }
        return try withLock {
            try db.transaction {
                let id = UUID().uuidString.lowercased()
                try db.execute("""
                INSERT INTO subjects(id, title, subtitle, color_hex, created_at, updated_at, revision, content_hash)
                VALUES(?, ?, ?, ?, ?, ?, 0, '');
                """, [id, cleanTitle, subtitle?.trimmed.isEmpty == false ? subtitle!.trimmed : nil, colorHex, now.timeIntervalSince1970, now.timeIntervalSince1970])
                try touchSubjectUnsafe(id, now: now)
                return try fetchSubjectUnsafe(id)
            }
        }
    }

    @discardableResult
    public func updateSubjectMeta(id: String, title: String, subtitle: String?, colorHex: String, now: Date = Date()) throws -> Subject {
        let cleanTitle = title.trimmed
        guard !cleanTitle.isEmpty else { throw StoreError.invalidInput(EZL("Название предмета не может быть пустым.")) }
        return try withLock {
            try db.transaction {
                _ = try fetchSubjectUnsafe(id)
                try db.execute(
                    "UPDATE subjects SET title = ?, subtitle = ?, color_hex = ? WHERE id = ?;",
                    [cleanTitle, subtitle?.trimmed.isEmpty == false ? subtitle!.trimmed : nil, colorHex, id]
                )
                try touchSubjectUnsafe(id, now: now)
                return try fetchSubjectUnsafe(id)
            }
        }
    }

    public func deleteSubject(id: String) throws {
        try withLock {
            try db.transaction {
                _ = try fetchSubjectUnsafe(id)
                try db.execute("DELETE FROM topic_search WHERE subject_id = ?;", [id])
                try db.execute("DELETE FROM subjects WHERE id = ?;", [id])
            }
        }
    }

    // MARK: - Import

    public func importMatches(fileName: String, sha256: String) throws -> [ImportMatch] {
        try withLock {
            let cleanName = (fileName as NSString).lastPathComponent
            let rows = try db.query("""
            SELECT i.subject_id, s.title, i.source_sha256, i.file_name, i.imported_at
            FROM imports i
            JOIN subjects s ON s.id = i.subject_id
            WHERE i.source_sha256 = ? OR lower(i.file_name) = lower(?)
            ORDER BY i.imported_at DESC;
            """, [sha256, cleanName]) { row in
                (row.text(0) ?? "", row.text(1) ?? "", row.text(2) ?? "", row.text(3) ?? "", row.double(4) ?? 0)
            }
            var order: [String] = []
            var grouped: [String: ImportMatch] = [:]
            for row in rows {
                let (subjectId, title, hash, name, importedAt) = row
                if var existing = grouped[subjectId] {
                    existing.showsExactHashMatch = existing.showsExactHashMatch || hash == sha256
                    grouped[subjectId] = existing
                } else {
                    order.append(subjectId)
                    grouped[subjectId] = ImportMatch(
                        subjectId: subjectId,
                        subjectTitle: title,
                        showsExactHashMatch: hash == sha256,
                        lastFileName: name,
                        lastImportedAt: date(importedAt)
                    )
                }
            }
            return order.compactMap { grouped[$0] }
        }
    }

    @discardableResult
    public func saveImportedDocument(
        _ result: ParseResult,
        fileName: String,
        titleOverride: String? = nil,
        colorHex: String? = nil,
        replacingSubjectId: String? = nil,
        parserVersion: String = ParserInfo.version,
        now: Date = Date()
    ) throws -> Subject {
        try withLock {
            try db.transaction {
                let cleanFileName = (fileName as NSString).lastPathComponent
                let document = result.document
                let subjectId: String
                let created: Date
                let chosenColor: String
                let finalTitle = (titleOverride?.trimmed.isEmpty == false ? titleOverride!.trimmed : document.title.trimmed)
                let safeTitle = finalTitle.isEmpty ? "Документ" : finalTitle
                let footnotesJSON = try CanonicalJSON.string(document.footnotes)

                if let existingId = replacingSubjectId {
                    let existing = try fetchSubjectUnsafe(existingId)
                    subjectId = existingId
                    created = existing.createdAt
                    chosenColor = colorHex ?? existing.colorHex
                    try db.execute("DELETE FROM topic_search WHERE subject_id = ?;", [subjectId])
                    try db.execute("DELETE FROM topics WHERE subject_id = ?;", [subjectId])
                    try db.execute("DELETE FROM assets WHERE subject_id = ?;", [subjectId])
                    try db.execute("""
                    UPDATE subjects SET title = ?, subtitle = ?, color_hex = ?, footnotes_json = ? WHERE id = ?;
                    """, [safeTitle, document.subtitle, chosenColor, footnotesJSON, subjectId])
                } else {
                    subjectId = UUID().uuidString.lowercased()
                    created = now
                    chosenColor = colorHex ?? "#2F6FED"
                    try db.execute("""
                    INSERT INTO subjects(id, title, subtitle, color_hex, created_at, updated_at, revision, content_hash, footnotes_json)
                    VALUES(?, ?, ?, ?, ?, ?, 0, '', ?);
                    """, [subjectId, safeTitle, document.subtitle, chosenColor, created.timeIntervalSince1970, now.timeIntervalSince1970, footnotesJSON])
                }

                for (index, sourceTopic) in document.topics.enumerated() {
                    let topicId = "\(subjectId)-t\(String(format: "%02d", index + 1))"
                    let remapped = remapTopic(sourceTopic, topicId: topicId)
                    try insertTopicRowUnsafe(remapped, subjectId: subjectId, now: now)
                }

                for meta in document.assets {
                    let data = result.assetData[meta.id] ?? Data()
                    try db.execute("""
                    INSERT OR REPLACE INTO assets(subject_id, id, sha256, mime, width, height, byte_count, file_name, data)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """, [subjectId, meta.id, meta.sha256, meta.mime, meta.width, meta.height, data.count, meta.fileName, data])
                }

                let statsJSON = try CanonicalJSON.string(result.stats)
                let diagnosticsJSON = formatDiagnosticJSON(result.diagnostics) ?? "[]"
                try db.execute("""
                INSERT INTO imports(id, subject_id, file_name, source_sha256, parser_version, imported_at, stats_json, diagnostics_json)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?);
                """, [UUID().uuidString.lowercased(), subjectId, cleanFileName, result.sourceSHA256, parserVersion, now.timeIntervalSince1970, statsJSON, diagnosticsJSON])

                try touchSubjectUnsafe(subjectId, now: now)
                return try fetchSubjectUnsafe(subjectId)
            }
        }
    }

    public func importHistory(subjectId: String) throws -> [ImportRecord] {
        try withLock {
            try db.query("""
            SELECT id, subject_id, file_name, source_sha256, parser_version, imported_at, stats_json, diagnostics_json
            FROM imports WHERE subject_id = ? ORDER BY imported_at DESC;
            """, [subjectId]) { row in
                let stats = (try? CanonicalJSON.decode(ParseStats.self, from: Data((row.text(6) ?? "{}").utf8))) ?? ParseStats()
                let diagnostics = (try? CanonicalJSON.decode([Diagnostic].self, from: Data((row.text(7) ?? "[]").utf8))) ?? []
                return ImportRecord(
                    id: row.text(0) ?? "",
                    subjectId: row.text(1) ?? "",
                    fileName: row.text(2) ?? "",
                    sourceSHA256: row.text(3) ?? "",
                    parserVersion: row.text(4) ?? "",
                    importedAt: date(row.double(5) ?? 0),
                    stats: stats,
                    diagnostics: diagnostics
                )
            }
        }
    }

    // MARK: - Topics

    public func listTopics(subjectId: String) throws -> [TopicSummary] {
        try withLock { try listTopicsUnsafe(subjectId: subjectId) }
    }

    private func listTopicsUnsafe(subjectId: String) throws -> [TopicSummary] {
        try db.query("""
        SELECT id, subject_id, ordinal, title, metadata, is_manual
        FROM topics WHERE subject_id = ? ORDER BY ordinal ASC, id ASC;
        """, [subjectId]) { row in
            TopicSummary(
                id: row.text(0) ?? "",
                subjectId: row.text(1) ?? subjectId,
                ordinal: row.int(2) ?? 0,
                title: row.text(3) ?? "",
                metadata: row.text(4),
                isManual: (row.int(5) ?? 0) != 0
            )
        }
    }

    public func fetchTopic(id: String) throws -> Topic {
        try withLock {
            let rows = try db.query("SELECT payload FROM topics WHERE id = ?;", [id]) { row in
                row.data(0) ?? Data()
            }
            guard let data = rows.first else { throw StoreError.notFound("вопрос \(id)") }
            return try CanonicalJSON.decode(Topic.self, from: data)
        }
    }

    public func fetchTopics(subjectId: String) throws -> [Topic] {
        try withLock {
            let payloads = try db.query("SELECT payload FROM topics WHERE subject_id = ? ORDER BY ordinal ASC, id ASC;", [subjectId]) { row in
                row.data(0) ?? Data()
            }
            return try payloads.map { try CanonicalJSON.decode(Topic.self, from: $0) }
        }
    }

    public func searchTopics(subjectId: String, query: String) throws -> [TopicSummary] {
        try withLock {
            let clean = query.trimmed
            if clean.isEmpty { return try listTopicsUnsafe(subjectId: subjectId) }
            let normalized = clean.normalizedForSearch()
            let tokens = normalized.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            if !tokens.isEmpty {
                let match = tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
                if let rows = try? db.query("""
                SELECT t.id, t.subject_id, t.ordinal, t.title, t.metadata, t.is_manual
                FROM topic_search
                JOIN topics t ON t.id = topic_search.topic_id
                WHERE topic_search.subject_id = ? AND topic_search MATCH ?
                ORDER BY t.ordinal ASC, t.id ASC;
                """, [subjectId, match], map: { row in
                    TopicSummary(
                        id: row.text(0) ?? "",
                        subjectId: row.text(1) ?? subjectId,
                        ordinal: row.int(2) ?? 0,
                        title: row.text(3) ?? "",
                        metadata: row.text(4),
                        isManual: (row.int(5) ?? 0) != 0
                    )
                }), !rows.isEmpty {
                    return rows
                }
            }
            let escaped = normalized
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            let pattern = "%\(escaped)%"
            return try db.query("""
            SELECT id, subject_id, ordinal, title, metadata, is_manual
            FROM topics
            WHERE subject_id = ? AND (title_norm LIKE ? ESCAPE '\\' OR search_text LIKE ? ESCAPE '\\')
            ORDER BY ordinal ASC, id ASC;
            """, [subjectId, pattern, pattern]) { row in
                TopicSummary(
                    id: row.text(0) ?? "",
                    subjectId: row.text(1) ?? subjectId,
                    ordinal: row.int(2) ?? 0,
                    title: row.text(3) ?? "",
                    metadata: row.text(4),
                    isManual: (row.int(5) ?? 0) != 0
                )
            }
        }
    }

    @discardableResult
    public func addManualTopic(subjectId: String, title: String, answer: String, metadata: String? = nil, now: Date = Date()) throws -> Topic {
        let cleanTitle = title.trimmed
        guard !cleanTitle.isEmpty else { throw StoreError.invalidInput(EZL("Название вопроса не может быть пустым.")) }
        return try withLock {
            try db.transaction {
                _ = try fetchSubjectUnsafe(subjectId)
                let maxOrdinal = try db.query("SELECT COALESCE(MAX(ordinal), 0) FROM topics WHERE subject_id = ?;", [subjectId]) { $0.int(0) ?? 0 }.first ?? 0
                let topicId = "\(subjectId)-manual-\(UUID().uuidString.lowercased())"
                let spans: [InlineSpan] = answer.trimmed.isEmpty ? [] : [InlineSpan(text: answer)]
                let blocks: [Block] = spans.isEmpty ? [] : [.paragraph(spans)]
                let topic = Topic(
                    id: topicId,
                    ordinal: maxOrdinal + 1,
                    title: cleanTitle,
                    metadata: metadata,
                    sections: [SectionNode(id: "\(topicId)-s1", level: 2, title: "Ответ", blocks: blocks, children: [])],
                    isManual: true
                )
                try insertTopicRowUnsafe(topic, subjectId: subjectId, now: now)
                try touchSubjectUnsafe(subjectId, now: now)
                return topic
            }
        }
    }

    @discardableResult
    public func updateManualTopic(id: String, title: String, answer: String, now: Date = Date()) throws -> Topic {
        let cleanTitle = title.trimmed
        guard !cleanTitle.isEmpty else { throw StoreError.invalidInput(EZL("Название вопроса не может быть пустым.")) }
        return try withLock {
            try db.transaction {
                let rows = try db.query("SELECT subject_id, is_manual, payload FROM topics WHERE id = ?;", [id]) { row in
                    (row.text(0) ?? "", row.int(1) ?? 0, row.data(2) ?? Data())
                }
                guard let row = rows.first else { throw StoreError.notFound("вопрос \(id)") }
                guard row.1 != 0 else { throw StoreError.readOnlyTopic }
                let oldTopic = try CanonicalJSON.decode(Topic.self, from: row.2)
                let spans: [InlineSpan] = answer.trimmed.isEmpty ? [] : [InlineSpan(text: answer)]
                let blocks: [Block] = spans.isEmpty ? [] : [.paragraph(spans)]
                var updated = oldTopic
                updated.title = cleanTitle
                if updated.sections.isEmpty {
                    updated.sections = [SectionNode(id: "\(id)-s1", level: 2, title: "Ответ", blocks: blocks, children: [])]
                } else {
                    updated.sections[0].blocks = blocks
                }
                let payload = try CanonicalJSON.encode(updated)
                let plain = updated.searchText
                let titleNorm = updated.title.normalizedForSearch()
                let searchNorm = plain.normalizedForSearch()
                try db.execute("""
                UPDATE topics SET title = ?, payload = ?, plain_text = ?, title_norm = ?, search_text = ?, updated_at = ?
                WHERE id = ?;
                """, [updated.title, payload, plain, titleNorm, searchNorm, now.timeIntervalSince1970, id])
                try db.execute("DELETE FROM topic_search WHERE topic_id = ?;", [id])
                try db.execute("INSERT INTO topic_search(subject_id, topic_id, title, body) VALUES(?, ?, ?, ?);", [row.0, id, titleNorm, searchNorm])
                try touchSubjectUnsafe(row.0, now: now)
                return updated
            }
        }
    }

    /// Updates an existing topic (including imported topics) with edited blocks.
    /// Creates a new subject revision, updates FTS and marks the subject pending for Watch sync.
    @discardableResult
    public func updateTopic(id: String, title: String, sections: [SectionNode], now: Date = Date()) throws -> Topic {
        let cleanTitle = title.trimmed
        guard !cleanTitle.isEmpty else { throw StoreError.invalidInput(EZL("Название вопроса не может быть пустым.")) }
        return try withLock {
            try db.transaction {
                let rows = try db.query("SELECT subject_id, payload FROM topics WHERE id = ?;", [id]) { row in
                    (row.text(0) ?? "", row.data(1) ?? Data())
                }
                guard let row = rows.first else { throw StoreError.notFound("вопрос \(id)") }
                let oldTopic = try CanonicalJSON.decode(Topic.self, from: row.1)
                var updated = oldTopic
                updated.title = cleanTitle
                updated.sections = sections
                let payload = try CanonicalJSON.encode(updated)
                let plain = updated.searchText
                let titleNorm = updated.title.normalizedForSearch()
                let searchNorm = plain.normalizedForSearch()
                try db.execute("""
                UPDATE topics SET title = ?, payload = ?, plain_text = ?, title_norm = ?, search_text = ?, updated_at = ?
                WHERE id = ?;
                """, [updated.title, payload, plain, titleNorm, searchNorm, now.timeIntervalSince1970, id])
                try db.execute("DELETE FROM topic_search WHERE topic_id = ?;", [id])
                try db.execute("INSERT INTO topic_search(subject_id, topic_id, title, body) VALUES(?, ?, ?, ?);", [row.0, id, titleNorm, searchNorm])
                try touchSubjectUnsafe(row.0, now: now)
                return updated
            }
        }
    }

    public func deleteTopic(id: String, now: Date = Date()) throws {
        try withLock {
            try db.transaction {
                let rows = try db.query("SELECT subject_id FROM topics WHERE id = ?;", [id]) { $0.text(0) ?? "" }
                guard let subjectId = rows.first else { throw StoreError.notFound("вопрос \(id)") }
                try deleteTopicRowsUnsafe(id, subjectId: subjectId)
                let remaining = try db.query("SELECT id FROM topics WHERE subject_id = ? ORDER BY ordinal ASC, id ASC;", [subjectId]) { $0.text(0) ?? "" }
                for (index, topicId) in remaining.enumerated() {
                    try db.execute("UPDATE topics SET ordinal = ? WHERE id = ?;", [index + 1, topicId])
                }
                try touchSubjectUnsafe(subjectId, now: now)
            }
        }
    }

    // MARK: - Assets & snapshots

    public func assetMetas(subjectId: String) throws -> [AssetMeta] {
        try withLock {
            try db.query("""
            SELECT id, sha256, mime, width, height, byte_count, file_name
            FROM assets WHERE subject_id = ? ORDER BY id ASC;
            """, [subjectId]) { row in
                AssetMeta(
                    id: row.text(0) ?? "",
                    sha256: row.text(1) ?? "",
                    mime: row.text(2) ?? "application/octet-stream",
                    width: row.int(3),
                    height: row.int(4),
                    byteCount: row.int(5) ?? 0,
                    fileName: row.text(6)
                )
            }
        }
    }

    public func assetData(subjectId: String, assetId: String) throws -> Data? {
        try withLock {
            try db.query("SELECT data FROM assets WHERE subject_id = ? AND id = ?;", [subjectId, assetId]) { $0.data(0) ?? Data() }.first
        }
    }

    public func snapshot(subjectId: String) throws -> SubjectSnapshot {
        try withLock {
            let subject = try fetchSubjectUnsafe(subjectId)
            let topics = try db.query("SELECT payload FROM topics WHERE subject_id = ? ORDER BY ordinal ASC, id ASC;", [subjectId]) { row in
                try CanonicalJSON.decode(Topic.self, from: row.data(0) ?? Data())
            }
            let metas = try assetMetas(subjectId: subjectId)
            return SubjectSnapshot(subject: subject, topics: topics, assets: metas)
        }
    }

    public func installSnapshot(_ snapshot: SubjectSnapshot, assetData: [String: Data], remoteRevision: Int? = nil, now: Date = Date()) throws {
        try withLock {
            try db.transaction {
                let subject = snapshot.subject
                let footnotesJSON = try CanonicalJSON.string(subject.footnotes)
                try db.execute("""
                INSERT INTO subjects(id, title, subtitle, color_hex, created_at, updated_at, revision, content_hash, footnotes_json)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    subtitle = excluded.subtitle,
                    color_hex = excluded.color_hex,
                    created_at = excluded.created_at,
                    updated_at = excluded.updated_at,
                    revision = excluded.revision,
                    content_hash = excluded.content_hash,
                    footnotes_json = excluded.footnotes_json;
                """, [
                    subject.id, subject.title, subject.subtitle, subject.colorHex,
                    subject.createdAt.timeIntervalSince1970, subject.updatedAt.timeIntervalSince1970,
                    subject.revision, subject.contentHash, footnotesJSON
                ])
                try db.execute("DELETE FROM topic_search WHERE subject_id = ?;", [subject.id])
                try db.execute("DELETE FROM topics WHERE subject_id = ?;", [subject.id])
                try db.execute("DELETE FROM assets WHERE subject_id = ?;", [subject.id])
                for topic in snapshot.topics {
                    try insertTopicRowUnsafe(topic, subjectId: subject.id, now: now)
                }
                for meta in snapshot.assets {
                    let data = assetData[meta.id] ?? Data()
                    try db.execute("""
                    INSERT OR REPLACE INTO assets(subject_id, id, sha256, mime, width, height, byte_count, file_name, data)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """, [subject.id, meta.id, meta.sha256, meta.mime, meta.width, meta.height, data.count, meta.fileName, data])
                }
                try db.execute("""
                INSERT INTO watch_sync(subject_id, watch_revision, remote_revision, status, last_synced_at, last_error)
                VALUES(?, ?, ?, 'synced', ?, NULL)
                ON CONFLICT(subject_id) DO UPDATE SET
                    watch_revision = excluded.watch_revision,
                    remote_revision = excluded.remote_revision,
                    status = 'synced',
                    last_synced_at = excluded.last_synced_at,
                    last_error = NULL;
                """, [subject.id, subject.revision, remoteRevision ?? subject.revision, now.timeIntervalSince1970])
            }
        }
    }

    // MARK: - Sync state

    public func syncState(subjectId: String) throws -> WatchSyncState {
        try withLock { try syncStateUnsafe(subjectId) }
    }

    public func markSynced(subjectId: String, revision: Int, now: Date = Date()) throws {
        try withLock {
            let subject = try fetchSubjectUnsafe(subjectId)
            let status: SyncStatus = revision >= subject.revision ? .synced : .pending
            try db.execute("""
            INSERT INTO watch_sync(subject_id, watch_revision, remote_revision, status, last_synced_at, last_error)
            VALUES(?, ?, ?, ?, ?, NULL)
            ON CONFLICT(subject_id) DO UPDATE SET
                watch_revision = excluded.watch_revision,
                remote_revision = excluded.remote_revision,
                status = excluded.status,
                last_synced_at = excluded.last_synced_at,
                last_error = NULL;
            """, [subjectId, revision, subject.revision, status.rawValue, now.timeIntervalSince1970])
        }
    }

    public func markSyncPending(subjectId: String, now: Date = Date()) throws {
        try withLock {
            let subject = try fetchSubjectUnsafe(subjectId)
            try db.execute("""
            INSERT INTO watch_sync(subject_id, watch_revision, remote_revision, status, last_synced_at, last_error)
            VALUES(?, NULL, ?, 'pending', NULL, NULL)
            ON CONFLICT(subject_id) DO UPDATE SET
                remote_revision = excluded.remote_revision,
                status = CASE
                    WHEN watch_sync.watch_revision IS NOT NULL AND watch_sync.watch_revision >= excluded.remote_revision THEN 'synced'
                    ELSE 'pending'
                END,
                last_error = NULL;
            """, [subjectId, subject.revision])
            _ = now
        }
    }

    public func markSyncError(subjectId: String, message: String) throws {
        try withLock {
            let subject = try fetchSubjectUnsafe(subjectId)
            try db.execute("""
            INSERT INTO watch_sync(subject_id, watch_revision, remote_revision, status, last_synced_at, last_error)
            VALUES(?, NULL, ?, 'error', NULL, ?)
            ON CONFLICT(subject_id) DO UPDATE SET
                remote_revision = excluded.remote_revision,
                status = 'error',
                last_error = excluded.last_error;
            """, [subjectId, subject.revision, message])
        }
    }

    public func setRemoteRevision(subjectId: String, revision: Int) throws {
        try withLock {
            let subject = try fetchSubjectUnsafe(subjectId)
            try db.execute("""
            INSERT INTO watch_sync(subject_id, watch_revision, remote_revision, status, last_synced_at, last_error)
            VALUES(?, NULL, ?, 'pending', NULL, NULL)
            ON CONFLICT(subject_id) DO UPDATE SET
                remote_revision = excluded.remote_revision,
                status = CASE
                    WHEN watch_sync.watch_revision IS NOT NULL AND watch_sync.watch_revision >= excluded.remote_revision THEN 'synced'
                    ELSE 'pending'
                END,
                last_error = NULL;
            """, [subjectId, revision])
            _ = subject
        }
    }

    // MARK: - Storage

    public func storageSummary() throws -> StorageSummary {
        try withLock {
            let subjects = try db.query("SELECT COUNT(*) FROM subjects;") { $0.int(0) ?? 0 }.first ?? 0
            let topics = try db.query("SELECT COUNT(*), COALESCE(SUM(length(payload)), 0) FROM topics;") { ($0.int(0) ?? 0, $0.int(1) ?? 0) }.first ?? (0, 0)
            let assets = try db.query("SELECT COUNT(*), COALESCE(SUM(length(data)), 0) FROM assets;") { ($0.int(0) ?? 0, $0.int(1) ?? 0) }.first ?? (0, 0)
            return StorageSummary(
                subjectCount: subjects,
                topicCount: topics.0,
                assetCount: assets.0,
                topicBytes: topics.1,
                assetBytes: assets.1,
                totalBytes: topics.1 + assets.1
            )
        }
    }
}
