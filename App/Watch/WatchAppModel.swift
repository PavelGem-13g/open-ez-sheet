import Foundation
import SwiftUI
import EZSheetCore
import EZSheetStore
import SyncKit

extension ReaderTheme {
    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
final class WatchAppModel: ObservableObject {
    let store: EZSheetStore
    let installer: WatchBundleInstaller
    @Published var subjects: [SubjectSummary] = []
    @Published var readingSettings: ReadingSettings
    @Published var dataVersion = 0
    private var bridge: WatchConnectivityBridge?

    init() {
        let createdStore: EZSheetStore
        if let diskStore = try? EZSheetStore() {
            createdStore = diskStore
        } else {
            createdStore = try! EZSheetStore(inMemory: true)
        }
        self.store = createdStore
        let installer = WatchBundleInstaller(store: createdStore)
        self.installer = installer
        var initialSettings = ReadingSettingsStore.load()
        #if DEBUG
        initialSettings = Self.applyUITestEnvironment(to: createdStore, settings: initialSettings)
        #endif
        self.readingSettings = initialSettings
        self.refresh()

        self.bridge = WatchConnectivityBridge(
            onContext: { [weak self] context in
                Task { @MainActor in
                    self?.applyApplicationContext(context)
                }
            },
            onBundle: { [weak self] url in
                let ack: WatchAck
                do {
                    let outcome = try installer.install(bundleURL: url)
                    let manifest = try SyncBundleCodec.peekManifest(bundleURL: url)
                    ack = installer.acknowledge(outcome, manifest: manifest)
                } catch {
                    ack = installer.errorAck(bundleURL: url, error: error)
                }
                Task { @MainActor in
                    self?.refresh()
                }
                return ack
            }
        )
    }

    func refresh() {
        do {
            subjects = try store.listSubjects()
        } catch {
            subjects = []
        }
        dataVersion += 1
    }

    func subjectSummary(_ id: String) -> SubjectSummary? {
        subjects.first { $0.subject.id == id }
    }

    func applyApplicationContext(_ context: [String: String]) {
        guard let subjectId = context["activeSubjectId"],
              let revisionText = context["activeRevision"],
              let revision = Int(revisionText) else { return }
        if (try? store.fetchSubject(subjectId)) != nil {
            try? store.setRemoteRevision(subjectId: subjectId, revision: revision)
            refresh()
        }
    }

    func updateSettings(_ settings: ReadingSettings) {
        var clamped = settings
        clamped.clamp()
        readingSettings = clamped
        ReadingSettingsStore.save(clamped)
    }

    #if DEBUG
    /// Deterministic seeded state for automated Watch UI tests. It is only compiled
    /// into Debug builds and only activates when the test runner sets its environment.
    private static func applyUITestEnvironment(to store: EZSheetStore, settings: ReadingSettings) -> ReadingSettings {
        let env = ProcessInfo.processInfo.environment
        var current = settings
        if env["EZSHEET_WATCH_UI_TEST_RESET"] == "1" {
            if let summaries = try? store.listSubjects() {
                for summary in summaries {
                    try? store.deleteSubject(id: summary.subject.id)
                }
            }
            UserDefaults.standard.removeObject(forKey: ReadingSettingsStore.defaultKey)
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("openezsheet.watch.") {
                UserDefaults.standard.removeObject(forKey: key)
            }
            current = ReadingSettings()
        }
        if env["EZSHEET_WATCH_UI_TEST_SEED"] == "1",
           ((try? store.listSubjects())?.isEmpty ?? true) {
            seedWatchUITestDocument(into: store)
        }
        return current
    }

    private static let uiTestTopicTitles = [
        "Вопрос 01. История C/C++. Парадигмы ООП",
        "Вопрос 02. Этапы компиляции. Препроцессор: директивы и макроподстановки. Модули",
        "Вопрос 03. Объектный файл. Декорирование. Компоновщик",
        "Вопрос 04. Запуск программы. Размещение сегментов в памяти. Виртуальная память",
        "Вопрос 05. Классы управления памятью, кеш-память, стек, куча",
        "Вопрос 06. Указатели, интеллектуальные указатели",
        "Вопрос 07. Функции, виды передачи аргументов, встраиваемые функции, перегрузка функций",
        "Вопрос 08. Пространство имён, функции высшего порядка, указатель на функцию, λ-функции, функторы",
        "Вопрос 09. Файлы, файловый дескриптор, работа с файлами в C/C++",
        "Вопрос 10. Структуры и классы: понятие, отличия. Конструктор, деструктор, специальные функции-члены, ссылка на себя",
        "Вопрос 11. Идиома RAII, модификаторы доступа класса, константные методы, перегрузка методов",
        "Вопрос 12. Абстрактный класс, виртуальные функции, приведение типов вверх и вниз по иерархии, POD",
        "Вопрос 13. Шаблоны, инстанцирование шаблона, специализация шаблона",
        "Вопрос 14. Псевдонимы типов, SFINAE, range-based for, auto, structured binding, decltype, enable_if, type_traits, variadic templates",
        "Вопрос 15. Исключения, раскрутка стека, ключевое слово noexcept, гарантии безопасности исключений, точки следования (sequence points)",
        "Вопрос 16. STL: аллокаторы, контейнеры, адаптеры, итераторы",
        "Вопрос 17. Многопоточность. std::thread, std::future, std::async, std::promise",
        "Вопрос 18. Многопоточность. Барьеры в памяти, std::atomic, std::packaged_task, std::mutex, condition_variable"
    ]

    private static func seedWatchUITestDocument(into store: EZSheetStore) {
        let table = TableBlock(
            header: TableRow(cells: [
                TableCell(spans: [InlineSpan(text: "Поле")]),
                TableCell(spans: [InlineSpan(text: "Значение")])
            ]),
            rows: [
                TableRow(cells: [
                    TableCell(spans: [InlineSpan(text: "Адрес")]),
                    TableCell(spans: [InlineSpan(text: "0x7FFE")])
                ]),
                TableRow(cells: [
                    TableCell(spans: [InlineSpan(text: "Тип")]),
                    TableCell(spans: [InlineSpan(text: "int*")])
                ])
            ],
            columnCount: 2
        )
        let richBlocks: [Block] = [
            .paragraph([
                InlineSpan(text: "Указатель хранит адрес объекта, например "),
                InlineSpan(text: "int* p = &x;", code: true),
                InlineSpan(text: ".")
            ]),
            .table(table),
            .code(text: "int main() {\n    int x = 42;\n    int* p = &x;\n    return *p;\n}", language: "cpp"),
            .list(ListBlock(items: [
                ListItem(level: 0, marker: "•", spans: [InlineSpan(text: "Первый пункт")]),
                ListItem(level: 1, marker: "◦", spans: [InlineSpan(text: "Вложенный пункт")])
            ]))
        ]

        var topics: [Topic] = []
        for (index, title) in uiTestTopicTitles.enumerated() {
            let ordinal = index + 1
            let topicId = "watch-ui-t\(ordinal)"
            let blocks: [Block]
            switch ordinal {
            case 1:
                blocks = richBlocks
            case 2:
                blocks = [.paragraph([InlineSpan(text: "Ссылка — это псевдоним существующего объекта.")])]
            default:
                blocks = [.paragraph([InlineSpan(text: "Материал по вопросу \(ordinal) доступен офлайн.")])]
            }
            let sections: [SectionNode]
            if ordinal == 1 {
                sections = [
                    SectionNode(id: "watch-ui-s1", level: 2, title: "Краткий ответ", blocks: blocks, children: []),
                    SectionNode(id: "watch-ui-s2", level: 2, title: "Пример на C++", blocks: blocks, children: [])
                ]
            } else {
                sections = [
                    SectionNode(
                        id: "watch-ui-s\(ordinal)",
                        level: 2,
                        title: "Краткий ответ",
                        blocks: blocks,
                        children: []
                    )
                ]
            }
            topics.append(Topic(
                id: topicId,
                ordinal: ordinal,
                title: title,
                metadata: String(format: "Лекции: %02d", ordinal),
                sections: sections,
                isManual: false
            ))
        }

        // Build and install a real sync bundle, so the seeded state matches
        // the post-sync Watch store (watchRevision == revision, status == synced).
        let subjectId = "watch-ui-subject"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let topicPayloads = topics.map { (topic: $0, payload: (try? CanonicalJSON.encode($0)) ?? Data()) }
        var parts = ["S|UI предмет|Офлайн-чтение|#2F6FED|[]"]
        for item in topicPayloads.sorted(by: { $0.topic.id < $1.topic.id }) {
            parts.append("T|\(item.topic.id)|\(item.payload.sha256Hex)")
        }
        let contentHash = parts.joined(separator: "\n").sha256Hex
        let subject = Subject(
            id: subjectId,
            title: "UI предмет",
            subtitle: "Офлайн-чтение",
            colorHex: "#2F6FED",
            createdAt: now,
            updatedAt: now,
            revision: 1,
            contentHash: contentHash
        )
        let snapshot = SubjectSnapshot(subject: subject, topics: topics, assets: [])
        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ezsheet-watch-ui-seed", isDirectory: true)
        guard let built = try? SyncBundleCodec.build(
            snapshot: snapshot,
            assetData: [:],
            now: now,
            baseDirectory: stagingRoot
        ) else { return }
        defer { try? FileManager.default.removeItem(at: built.fileURL) }
        let installer = WatchBundleInstaller(store: store, stagingRoot: stagingRoot)
        _ = try? installer.install(bundleURL: built.fileURL)
        installer.cleanStaging()
        try? FileManager.default.removeItem(at: stagingRoot)
    }
    #endif
}
