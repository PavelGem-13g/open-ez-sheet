import XCTest
import EZSheetCore
@testable import EZSheetStore

final class EZSheetStoreTests: XCTestCase {
    private func makeStore() throws -> EZSheetStore {
        try EZSheetStore(inMemory: true)
    }

    private func sampleResult() -> ParseResult {
        let topic1 = Topic(
            id: "t01",
            ordinal: 1,
            title: "Вопрос 01. Указатели",
            metadata: "Лекции: 01",
            sections: [
                SectionNode(id: "t01-s1", level: 2, title: "Краткий ответ", blocks: [
                    .paragraph([InlineSpan(text: "Сырые указатели и "), InlineSpan(text: "std::unique_ptr", code: true)]),
                    .code(text: "int main() {\n    return 0;\n}", language: "cpp")
                ], children: [
                    SectionNode(id: "t01-s1-c1", level: 3, title: "Подробнее", blocks: [
                        .table(TableBlock(header: TableRow(cells: [TableCell(spans: [InlineSpan(text: "Тип")]), TableCell(spans: [InlineSpan(text: "Смысл")])]), rows: [TableRow(cells: [TableCell(spans: [InlineSpan(text: "T*")]), TableCell(spans: [InlineSpan(text: "указатель")])])], columnCount: 2))
                    ])
                ])
            ],
            isManual: false
        )
        let topic2 = Topic(
            id: "t02",
            ordinal: 2,
            title: "Вопрос 02. Ссылки",
            sections: [SectionNode(id: "t02-s1", level: 2, title: "Ответ", blocks: [.paragraph([InlineSpan(text: "Ссылка — псевдоним объекта.")])])]
        )
        let meta = AssetMeta(id: "img-abc", sha256: "abc", mime: "image/png", width: 1, height: 1, byteCount: 4)
        let doc = NormalizedDocument(title: "Ответы к экзамену", subtitle: "Курс C++", frontMatter: [.paragraph([InlineSpan(text: "ВШЭ")])], topics: [topic1, topic2], assets: [meta], diagnostics: [], footnotes: [Footnote(id: "fn-1", text: "Сноска про указатели")])
        let stats = ParseStats()
        return ParseResult(document: doc, diagnostics: [], stats: stats, sourceSHA256: "deadbeef", assetData: ["img-abc": Data([1, 2, 3, 4])])
    }

    func testImportReplaceSearchAndDelete() throws {
        let store = try makeStore()
        let result = sampleResult()
        let subject = try store.saveImportedDocument(result, fileName: "answers.docx")
        XCTAssertEqual(subject.title, "Ответы к экзамену")
        XCTAssertEqual(subject.revision, 1)
        XCTAssertFalse(subject.contentHash.isEmpty)
        XCTAssertEqual(subject.footnotes, [Footnote(id: "fn-1", text: "Сноска про указатели")])

        let subjects = try store.listSubjects()
        XCTAssertEqual(subjects.count, 1)
        XCTAssertEqual(subjects[0].topicCount, 2)
        XCTAssertEqual(subjects[0].sync.status, .pending)

        let topics = try store.listTopics(subjectId: subject.id)
        XCTAssertEqual(topics.map(\.ordinal), [1, 2])
        XCTAssertTrue(topics[0].id.hasPrefix(subject.id))

        let first = try store.fetchTopic(id: topics[0].id)
        XCTAssertEqual(first.sections.count, 1)
        XCTAssertEqual(first.sections[0].children.count, 1)
        XCTAssertEqual(first.sections[0].children[0].blocks.count, 1)

        // FTS search + Cyrillic case folding + ё/е.
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "unique_ptr").map(\.ordinal), [1])
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "указател").map(\.ordinal), [1])
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "ПСЕВДОНИМ").map(\.ordinal), [2])
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "ссылка").map(\.ordinal), [2])
        XCTAssertTrue(try store.assetData(subjectId: subject.id, assetId: "img-abc") != nil)

        // Duplicate detection by hash and file name.
        let matches = try store.importMatches(fileName: "answers.docx", sha256: "deadbeef")
        XCTAssertEqual(matches.count, 1)
        XCTAssertTrue(matches[0].showsExactHashMatch)
        XCTAssertEqual(matches[0].subjectId, subject.id)

        // Replace preserves subject ID, removes old topics and assets.
        var changedDoc = result.document
        changedDoc.title = "Обновлённые ответы"
        changedDoc.topics = Array(result.document.topics.prefix(1))
        changedDoc.assets = []
        let changed = ParseResult(
            document: changedDoc,
            diagnostics: result.diagnostics,
            stats: result.stats,
            sourceSHA256: "deadbeef-v2",
            assetData: [:]
        )
        let replaced = try store.saveImportedDocument(changed, fileName: "answers-v2.docx", replacingSubjectId: subject.id)
        XCTAssertEqual(replaced.id, subject.id)
        XCTAssertEqual(replaced.title, "Обновлённые ответы")
        XCTAssertEqual(replaced.revision, 2)
        XCTAssertEqual(try store.listTopics(subjectId: subject.id).count, 1)
        XCTAssertEqual(try store.assetMetas(subjectId: subject.id).count, 0)
        XCTAssertNil(try store.assetData(subjectId: subject.id, assetId: "img-abc"))
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "ссылки").count, 0)

        try store.deleteSubject(id: subject.id)
        XCTAssertTrue(try store.listSubjects().isEmpty)
        XCTAssertTrue(try store.storageSummary().totalBytes == 0)
    }

    func testManualTopicEditingAndSearch() throws {
        let store = try makeStore()
        let subject = try store.createSubject(title: "Ручной предмет", subtitle: "Заметки")
        let topic = try store.addManualTopic(subjectId: subject.id, title: "Вопрос 1. RAII", answer: "Ресурс освобождается в деструкторе.")
        XCTAssertTrue(topic.isManual)
        XCTAssertEqual(topic.ordinal, 1)
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "деструктор").count, 1)

        let updated = try store.updateManualTopic(id: topic.id, title: "Вопрос 1. RAII и умные указатели", answer: "Обновлённый ответ про unique_ptr.")
        XCTAssertEqual(updated.title, "Вопрос 1. RAII и умные указатели")
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "unique_ptr").count, 1)
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "деструктор").count, 0)

        let second = try store.addManualTopic(subjectId: subject.id, title: "Вопрос 2", answer: "Второй")
        XCTAssertEqual(second.ordinal, 2)
        try store.deleteTopic(id: topic.id)
        XCTAssertEqual(try store.listTopics(subjectId: subject.id).map(\.ordinal), [1])
    }

    func testReadOnlyImportedTopicCannotBeEdited() throws {
        let store = try makeStore()
        let subject = try store.saveImportedDocument(sampleResult(), fileName: "a.docx")
        let topicId = try store.listTopics(subjectId: subject.id)[0].id
        XCTAssertThrowsError(try store.updateManualTopic(id: topicId, title: "Нельзя", answer: "Нельзя")) { error in
            XCTAssertEqual(error as? StoreError, .readOnlyTopic)
        }
    }

    func testEditImportedTopicCreatesRevisionUpdatesSearchAndPendingSync() throws {
        let store = try makeStore()
        let subject = try store.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        try store.markSynced(subjectId: subject.id, revision: subject.revision)
        let topicSummary = try store.listTopics(subjectId: subject.id)[0]
        var topic = try store.fetchTopic(id: topicSummary.id)
        topic.sections[0].blocks[0] = .paragraph([InlineSpan(text: "Отредактированный абзац про shared_ptr.")])
        topic.sections[0].children[0].blocks = [
            .code(text: "auto p = std::make_shared<int>(42);", language: "cpp")
        ]

        let updated = try store.updateTopic(id: topic.id, title: "Вопрос 01. Умные указатели", sections: topic.sections)
        XCTAssertEqual(updated.title, "Вопрос 01. Умные указатели")
        XCTAssertFalse(updated.isManual)
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "shared_ptr").count, 1)
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "Умные").count, 1)
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "указатели").count, 1)
        XCTAssertEqual(try store.searchTopics(subjectId: subject.id, query: "Сырые").count, 0)

        let changedSubject = try store.fetchSubject(subject.id)
        XCTAssertEqual(changedSubject.revision, subject.revision + 1)
        XCTAssertNotEqual(changedSubject.contentHash, subject.contentHash)
        let sync = try store.syncState(subjectId: subject.id)
        XCTAssertEqual(sync.status, .pending)
        XCTAssertEqual(sync.remoteRevision, changedSubject.revision)
        XCTAssertEqual(try store.fetchTopic(id: topic.id).sections[0].children[0].blocks.first?.plainText, "auto p = std::make_shared<int>(42);")

        // Invalid empty title is rejected without bumping revision.
        XCTAssertThrowsError(try store.updateTopic(id: topic.id, title: "   ", sections: topic.sections)) { error in
            XCTAssertEqual(error as? StoreError, .invalidInput("Название вопроса не может быть пустым."))
        }
        XCTAssertEqual(try store.fetchSubject(subject.id).revision, changedSubject.revision)
    }

    func testSnapshotInstallAndSyncState() throws {
        let phone = try makeStore()
        let watch = try makeStore()
        let subject = try phone.saveImportedDocument(sampleResult(), fileName: "answers.docx")
        let snapshot = try phone.snapshot(subjectId: subject.id)
        let assetData = try phone.assetData(subjectId: subject.id, assetId: "img-abc") ?? Data()
        try watch.installSnapshot(snapshot, assetData: ["img-abc": assetData])

        let watchSubjects = try watch.listSubjects()
        XCTAssertEqual(watchSubjects.count, 1)
        XCTAssertEqual(watchSubjects[0].subject.id, subject.id)
        XCTAssertEqual(watchSubjects[0].topicCount, 2)
        XCTAssertEqual(watchSubjects[0].sync.status, .synced)
        XCTAssertEqual(watchSubjects[0].sync.watchRevision, subject.revision)
        XCTAssertEqual(try watch.searchTopics(subjectId: subject.id, query: "unique_ptr").count, 1)
        XCTAssertEqual(try watch.assetData(subjectId: subject.id, assetId: "img-abc"), assetData)
        XCTAssertEqual(watchSubjects[0].subject.footnotes, [Footnote(id: "fn-1", text: "Сноска про указатели")])
        XCTAssertEqual(try watch.fetchSubject(subject.id).footnotes, subject.footnotes)

        // Newer remote revision makes the watch copy stale.
        try watch.setRemoteRevision(subjectId: subject.id, revision: subject.revision + 1)
        let stale = try watch.listSubjects()[0]
        XCTAssertTrue(stale.isStaleOnWatch)
        XCTAssertEqual(stale.sync.status, .pending)

        // Phone ack handling: old ack stays pending, latest becomes synced.
        try phone.markSynced(subjectId: subject.id, revision: subject.revision)
        XCTAssertEqual(try phone.listSubjects()[0].sync.status, .synced)
        try phone.updateSubjectMeta(id: subject.id, title: "Новое имя", subtitle: nil, colorHex: "#000000")
        let newRevision = try phone.fetchSubject(subject.id).revision
        try phone.markSynced(subjectId: subject.id, revision: newRevision - 1)
        XCTAssertEqual(try phone.listSubjects()[0].sync.status, .pending)
        try phone.markSynced(subjectId: subject.id, revision: newRevision)
        XCTAssertEqual(try phone.listSubjects()[0].sync.status, .synced)
    }

    func testPersistenceAcrossReopen() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ezsheet-test-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            let store = try EZSheetStore(url: temp)
            _ = try store.createSubject(title: "Постоянный")
            store.close()
        }
        let reopened = try EZSheetStore(url: temp)
        XCTAssertEqual(try reopened.listSubjects().count, 1)
        reopened.close()
    }

    func testDeleteSubjectCleansFTS() throws {
        let store = try makeStore()
        let subject = try store.saveImportedDocument(sampleResult(), fileName: "a.docx")
        try store.deleteSubject(id: subject.id)
        let subject2 = try store.createSubject(title: "Другой")
        XCTAssertTrue(try store.searchTopics(subjectId: subject2.id, query: "unique_ptr").isEmpty)
    }
}
