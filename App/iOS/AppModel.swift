import Foundation
import SwiftUI
import EZSheetCore
import EZSheetStore
import FormatKit
import SyncKit

struct ImportPreview {
    var tempURL: URL
    var fileName: String
    var result: ParseResult
    var matches: [ImportMatch]
    var titleOverride: String
    var h1AsTopics: Bool
    var descriptor: FormatDescriptor?
}

struct ImportSuccessInfo: Identifiable {
    let id = UUID()
    let subjectId: String
    let title: String
    let stats: ParseStats
}

struct ImportErrorInfo: Identifiable {
    let id = UUID()
    let code: String
    let message: String
    let cancelled: Bool
}

enum ImportConflictChoice {
    case replace(String)
    case copy
}

enum ImportPhase: Equatable {
    case idle
    case working(String)
    case preview(ImportPreview)
    case success(ImportSuccessInfo)
    case error(ImportErrorInfo)

    static func == (lhs: ImportPhase, rhs: ImportPhase) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle): return true
        case (.working(let a), .working(let b)): return a == b
        case (.preview(let a), .preview(let b)): return a.tempURL == b.tempURL && a.h1AsTopics == b.h1AsTopics && a.titleOverride == b.titleOverride && a.descriptor == b.descriptor
        case (.success(let a), .success(let b)): return a.id == b.id
        case (.error(let a), .error(let b)): return a.id == b.id
        default: return false
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let store: EZSheetStore
    let parser = DocumentParser()
    let transport: PhoneWatchSyncTransport
    let syncEngine: SyncEngine

    @Published var subjects: [SubjectSummary] = []
    @Published var readingSettings: ReadingSettings
    @Published var phase: ImportPhase = .idle
    @Published var showImportFlow = false
    @Published var syncingSubjectIds: Set<String> = []
    @Published var isSyncingAll = false
    @Published var lastError: String?
    @Published var dataVersion = 0
    @Published var logs: [String]
    @Published var lastSyncMessage: String?

    private var importTask: Task<Void, Never>?
    private var importGeneration = 0
    private var failedCopyURL: URL?
    private var lastAttempt: (fileName: String, h1AsTopics: Bool, titleOverride: String)?
    private let logKey = "openezsheet.localLog.v1"
    private let sharedGroupId = "group.com.openezsheet.app"

    init() {
        let createdStore: EZSheetStore
        if let diskStore = try? EZSheetStore() {
            createdStore = diskStore
        } else {
            createdStore = try! EZSheetStore(inMemory: true)
        }
        self.store = createdStore
        let transport = PhoneWatchSyncTransport()
        self.transport = transport
        self.syncEngine = SyncEngine(store: createdStore, transport: transport)
        self.readingSettings = ReadingSettingsStore.load()
        self.logs = (UserDefaults.standard.stringArray(forKey: "openezsheet.localLog.v1") ?? [])
        cleanTemporaryDirectories()
        refresh()
        transport.onWatchAvailabilityChanged = { [weak self] in
            Task { @MainActor in
                self?.syncPendingIfPossible()
            }
        }
        #if DEBUG
        applyUITestLaunchEnvironmentIfNeeded()
        #endif
    }

    // MARK: - Data

    func refresh() {
        do {
            subjects = try store.listSubjects()
        } catch {
            lastError = error.localizedDescription
        }
        dataVersion += 1
    }

    func subjectSummary(_ id: String) -> SubjectSummary? {
        subjects.first { $0.subject.id == id }
    }

    func updateSettings(_ settings: ReadingSettings) {
        var clamped = settings
        clamped.clamp()
        readingSettings = clamped
        ReadingSettingsStore.save(clamped)
    }

    private func cleanTemporaryDirectories() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        for name in ["ezsheet-import", "ezsheet-sync-build", "ezsheet-watch-staging"] {
            try? fm.removeItem(at: tmp.appendingPathComponent(name, isDirectory: true))
        }
    }

    // MARK: - Subjects and manual topics

    func createSubject(title: String, subtitle: String, colorHex: String) {
        do {
            let subject = try store.createSubject(title: title, subtitle: subtitle.trimmed.isEmpty ? nil : subtitle, colorHex: colorHex)
            log("subject created rev=\(subject.revision)")
            refresh()
            autoSync(subject.id)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func updateSubjectMeta(id: String, title: String, subtitle: String, colorHex: String) {
        do {
            let subject = try store.updateSubjectMeta(id: id, title: title, subtitle: subtitle.trimmed.isEmpty ? nil : subtitle, colorHex: colorHex)
            log("subject metadata updated rev=\(subject.revision)")
            refresh()
            autoSync(id)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func deleteSubject(id: String) {
        do {
            try store.deleteSubject(id: id)
            log("subject deleted")
            refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func addManualTopic(subjectId: String, title: String, answer: String) -> Bool {
        do {
            let topic = try store.addManualTopic(subjectId: subjectId, title: title, answer: answer)
            log("manual topic created ordinal=\(topic.ordinal)")
            refresh()
            autoSync(subjectId)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func updateManualTopic(id: String, subjectId: String, title: String, answer: String) -> Bool {
        do {
            let topic = try store.updateManualTopic(id: id, title: title, answer: answer)
            log("manual topic updated ordinal=\(topic.ordinal)")
            refresh()
            autoSync(subjectId)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func updateTopic(id: String, subjectId: String, title: String, sections: [SectionNode]) -> Bool {
        do {
            let topic = try store.updateTopic(id: id, title: title, sections: sections)
            let revision = try? store.fetchSubject(subjectId).revision
            log("topic updated ordinal=\(topic.ordinal) rev=\(revision ?? 0)")
            refresh()
            autoSync(subjectId)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func deleteTopic(id: String, subjectId: String) {
        do {
            try store.deleteTopic(id: id)
            log("topic deleted")
            refresh()
            autoSync(subjectId)
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Import

    func beginImport(url: URL) {
        cancelImportTaskOnly()
        showImportFlow = true
        let token = importGeneration
        importTask = Task { [weak self] in
            await self?.runImport(url: url, h1AsTopics: true, titleOverride: "", copySource: true, token: token)
        }
    }

    private func runImport(url: URL, h1AsTopics: Bool, titleOverride: String, copySource: Bool, token: Int, pdfPassword: String? = nil, acceptRestrictedPermissions: Bool = false) async {
        guard token == importGeneration else { return }
        phase = .working(copySource ? EZL("Подготовка файла…") : EZL("Разбор документа на устройстве…"))
        let fileName = url.lastPathComponent
        var workingURL = url
        var copied = false
        if copySource {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("ezsheet-import", isDirectory: true)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let safeName = (fileName as NSString).lastPathComponent
                let destination = dir.appendingPathComponent("\(UUID().uuidString.lowercased())-\(safeName)")
                try fm.copyItem(at: url, to: destination)
                #if os(iOS)
                try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
                #endif
                workingURL = destination
                copied = true
            } catch {
                guard token == importGeneration else { return }
                phase = .error(ImportErrorInfo(code: "file_copy_failed", message: EZLF("Не удалось скопировать выбранный файл: %@", error.localizedDescription), cancelled: false))
                return
            }
        }
        guard token == importGeneration else {
            if copied { try? FileManager.default.removeItem(at: workingURL) }
            return
        }
        failedCopyURL = nil
        lastAttempt = (fileName: fileName, h1AsTopics: h1AsTopics, titleOverride: titleOverride)
        do {
            try Task.checkCancellation()
            phase = .working(EZL("Разбор документа на устройстве…"))
            var options = DocumentImportOptions.default
            options.h1AsTopics = h1AsTopics
            options.pdfPassword = pdfPassword
            options.acceptRestrictedPermissions = acceptRestrictedPermissions
            let result = try await parser.parse(url: workingURL, options: options)
            try Task.checkCancellation()
            guard token == importGeneration else {
                if copied { try? FileManager.default.removeItem(at: workingURL) }
                return
            }
            let matches = try store.importMatches(fileName: fileName, sha256: result.sourceSHA256)
            phase = .preview(ImportPreview(
                tempURL: workingURL,
                fileName: fileName,
                result: result,
                matches: matches,
                titleOverride: titleOverride,
                h1AsTopics: h1AsTopics,
                descriptor: result.format.flatMap(ImportFormat.init(rawValue:))?.descriptor
            ))
            log("import parsed format=\(result.format ?? "unknown") topics=\(result.stats.topicCount) tables=\(result.stats.tableCount) code=\(result.stats.codeBlockCount) list=\(result.stats.listItemCount) diagnostics=\(result.diagnostics.count)")
        } catch is CancellationError {
            if copied { try? FileManager.default.removeItem(at: workingURL) }
            guard token == importGeneration else { return }
            phase = .idle
            showImportFlow = false
            log("import cancelled")
        } catch let error as ParserError {
            if error == .cancelled {
                if copied { try? FileManager.default.removeItem(at: workingURL) }
                guard token == importGeneration else { return }
                phase = .idle
                showImportFlow = false
                log("import cancelled")
                return
            }
            guard token == importGeneration else { return }
            failedCopyURL = workingURL
            phase = .error(ImportErrorInfo(code: error.code, message: error.localizedDescription, cancelled: false))
            log("import failed code=\(error.code)")
        } catch {
            guard token == importGeneration else { return }
            failedCopyURL = workingURL
            phase = .error(ImportErrorInfo(code: "import_failed", message: error.localizedDescription, cancelled: false))
            log("import failed code=import_failed")
        }
    }

    func setH1AsTopics(_ value: Bool) {
        guard case .preview(var preview) = phase else { return }
        guard preview.h1AsTopics != value else { return }
        preview.h1AsTopics = value
        phase = .preview(preview)
        cancelImportTaskOnly()
        let token = importGeneration
        let url = preview.tempURL
        let fileName = preview.fileName
        let titleOverride = preview.titleOverride
        importTask = Task { [weak self] in
            await self?.runImport(url: url, h1AsTopics: value, titleOverride: titleOverride, copySource: false, displayName: fileName, token: token)
        }
    }

    func setPreviewTitleOverride(_ value: String) {
        guard case .preview(var preview) = phase else { return }
        preview.titleOverride = value
        phase = .preview(preview)
    }

    private func runImport(url: URL, h1AsTopics: Bool, titleOverride: String, copySource: Bool, displayName: String, token: Int, pdfPassword: String? = nil, acceptRestrictedPermissions: Bool = false) async {
        guard token == importGeneration else { return }
        phase = .working(EZL("Пересчёт структуры…"))
        lastAttempt = (fileName: displayName, h1AsTopics: h1AsTopics, titleOverride: titleOverride)
        do {
            try Task.checkCancellation()
            var options = DocumentImportOptions.default
            options.h1AsTopics = h1AsTopics
            options.pdfPassword = pdfPassword
            options.acceptRestrictedPermissions = acceptRestrictedPermissions
            let result = try await parser.parse(url: url, options: options)
            try Task.checkCancellation()
            guard token == importGeneration else { return }
            let matches = try store.importMatches(fileName: displayName, sha256: result.sourceSHA256)
            phase = .preview(ImportPreview(
                tempURL: url,
                fileName: displayName,
                result: result,
                matches: matches,
                titleOverride: titleOverride,
                h1AsTopics: h1AsTopics,
                descriptor: result.format.flatMap(ImportFormat.init(rawValue:))?.descriptor
            ))
            log("import reparsed topics=\(result.stats.topicCount) h1AsTopics=\(h1AsTopics)")
        } catch is CancellationError {
            guard token == importGeneration else { return }
            phase = .idle
            showImportFlow = false
        } catch let error as ParserError {
            guard token == importGeneration else { return }
            if error == .cancelled {
                phase = .idle
                showImportFlow = false
            } else {
                failedCopyURL = url
                phase = .error(ImportErrorInfo(code: error.code, message: error.localizedDescription, cancelled: false))
                log("import failed code=\(error.code)")
            }
        } catch {
            guard token == importGeneration else { return }
            failedCopyURL = url
            phase = .error(ImportErrorInfo(code: "import_failed", message: error.localizedDescription, cancelled: false))
        }
    }

    func cancelImport() {
        cancelImportTaskOnly()
        if case .preview(let preview) = phase {
            try? FileManager.default.removeItem(at: preview.tempURL)
        }
        if let failedCopyURL {
            try? FileManager.default.removeItem(at: failedCopyURL)
            self.failedCopyURL = nil
        }
        phase = .idle
        showImportFlow = false
        log("import cancelled")
    }

    private func cancelImportTaskOnly() {
        importGeneration += 1
        importTask?.cancel()
        importTask = nil
    }

    func dismissImportFlow() {
        cancelImportTaskOnly()
        if case .preview(let preview) = phase {
            try? FileManager.default.removeItem(at: preview.tempURL)
        }
        if let failedCopyURL {
            try? FileManager.default.removeItem(at: failedCopyURL)
        }
        failedCopyURL = nil
        phase = .idle
        showImportFlow = false
    }

    func finishImportFlow() {
        phase = .idle
        showImportFlow = false
    }

    func retryLastImport() {
        guard let failedCopyURL else { return }
        cancelImportTaskOnly()
        let token = importGeneration
        let attempt = lastAttempt
        importTask = Task { [weak self] in
            await self?.runImport(
                url: failedCopyURL,
                h1AsTopics: attempt?.h1AsTopics ?? true,
                titleOverride: attempt?.titleOverride ?? "",
                copySource: false,
                displayName: attempt?.fileName ?? failedCopyURL.lastPathComponent,
                token: token
            )
        }
    }

    /// Retries a password-protected PDF with a password kept only in memory for this attempt.
    func retryPDFImport(password: String) {
        guard let failedCopyURL else { return }
        cancelImportTaskOnly()
        let token = importGeneration
        let attempt = lastAttempt
        importTask = Task { [weak self] in
            await self?.runImport(
                url: failedCopyURL,
                h1AsTopics: attempt?.h1AsTopics ?? true,
                titleOverride: attempt?.titleOverride ?? "",
                copySource: false,
                displayName: attempt?.fileName ?? failedCopyURL.lastPathComponent,
                token: token,
                pdfPassword: password
            )
        }
    }

    /// Continues importing a PDF after the user explicitly confirms restricted permissions.
    func confirmRestrictedPDFImport() {
        guard let failedCopyURL else { return }
        cancelImportTaskOnly()
        let token = importGeneration
        let attempt = lastAttempt
        importTask = Task { [weak self] in
            await self?.runImport(
                url: failedCopyURL,
                h1AsTopics: attempt?.h1AsTopics ?? true,
                titleOverride: attempt?.titleOverride ?? "",
                copySource: false,
                displayName: attempt?.fileName ?? failedCopyURL.lastPathComponent,
                token: token,
                acceptRestrictedPermissions: true
            )
        }
    }

    func confirmImport(choice: ImportConflictChoice) {
        guard case .preview(let preview) = phase else { return }
        let titleOverride = preview.titleOverride.trimmed
        let replacingId: String?
        switch choice {
        case .replace(let id): replacingId = id
        case .copy: replacingId = nil
        }
        do {
            let subject = try store.saveImportedDocument(
                preview.result,
                fileName: preview.fileName,
                titleOverride: titleOverride.isEmpty ? nil : titleOverride,
                replacingSubjectId: replacingId
            )
            try? FileManager.default.removeItem(at: preview.tempURL)
            log("import saved action=\(replacingId == nil ? "copy" : "replace") rev=\(subject.revision) topics=\(preview.result.stats.topicCount)")
            phase = .success(ImportSuccessInfo(subjectId: subject.id, title: subject.title, stats: preview.result.stats))
            refresh()
            autoSync(subject.id)
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Share extension inbox

    func importPendingFromSharedContainerIfNeeded() {
        guard phase == .idle, !showImportFlow else { return }
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: sharedGroupId) else { return }
        let inbox = container.appendingPathComponent("PendingImports", isDirectory: true)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]) else { return }
        let supportedExtensions = Set(FormatRegistry.supportedExtensions)
        let pending = files.filter { url in
            let lower = url.lastPathComponent.lowercased()
            if lower.hasSuffix(".fb2.zip") { return true }
            return supportedExtensions.contains(url.pathExtension.lowercased())
        }.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return da < db
        }
        guard let first = pending.first else { return }
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("ezsheet-import", isDirectory: true)
        try? fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let originalName = first.lastPathComponent.replacingOccurrences(of: #"^\d+_"#, with: "", options: .regularExpression)
        let destination = tmpDir.appendingPathComponent("shared-\(UUID().uuidString.lowercased())-\(originalName)")
        do {
            try fm.copyItem(at: first, to: destination)
            try? fm.removeItem(at: first)
            beginImport(url: destination)
        } catch {
            lastError = EZLF("Не удалось открыть файл из меню «Поделиться»: %@", error.localizedDescription)
        }
    }

    // MARK: - Sync

    private func autoSync(_ subjectId: String) {
        guard transport.canAutoSync else { return }
        syncSubject(subjectId)
    }

    /// Retries unconfirmed/pending transfers after reconnect, foreground or restart.
    func syncPendingIfPossible() {
        guard transport.canAutoSync else { return }
        guard let summaries = try? store.listSubjects() else { return }
        let pending = summaries.filter { summary in
            summary.sync.status != .synced || summary.isStaleOnWatch
        }
        guard !pending.isEmpty else { return }
        for summary in pending where !syncingSubjectIds.contains(summary.subject.id) {
            syncSubject(summary.subject.id)
        }
    }

    func syncSubject(_ subjectId: String) {
        guard !syncingSubjectIds.contains(subjectId) else { return }
        syncingSubjectIds.insert(subjectId)
        lastSyncMessage = EZL("Синхронизация…")
        Task { [weak self] in
            guard let self else { return }
            do {
                let ack = try await self.syncEngine.sync(subjectId: subjectId)
                self.log("sync acknowledged rev=\(ack.watchRevision ?? ack.revision)")
                self.lastSyncMessage = ack.message == "stale" ? EZL("На часах уже более новая ревизия.") : EZL("Синхронизировано.")
            } catch {
                self.log("sync failed code=\(self.syncErrorCode(error))")
                self.lastSyncMessage = error.localizedDescription
                self.lastError = EZLF("Синхронизация не удалась: %@", error.localizedDescription)
            }
            self.syncingSubjectIds.remove(subjectId)
            self.refresh()
        }
    }

    func syncAll() {
        guard !isSyncingAll else { return }
        isSyncingAll = true
        lastSyncMessage = EZL("Синхронизация всех предметов…")
        Task { [weak self] in
            guard let self else { return }
            let results = await self.syncEngine.syncPendingSubjects()
            let failed = results.filter { !$0.acknowledged }
            self.log("sync all finished ok=\(results.count - failed.count) failed=\(failed.count)")
            if failed.isEmpty {
                self.lastSyncMessage = results.isEmpty ? EZL("Всё уже синхронизировано.") : EZLF("Синхронизировано предметов: %ld.", Int64(results.count))
            } else {
                self.lastSyncMessage = EZLF("Не удалось синхронизировать: %ld.", Int64(failed.count))
                self.lastError = failed.compactMap(\.error).first ?? EZL("Ошибка синхронизации.")
            }
            self.isSyncingAll = false
            self.refresh()
        }
    }

    private func syncErrorCode(_ error: Error) -> String {
        if let syncError = error as? SyncError { return syncError.code }
        return "sync_error"
    }

    // MARK: - Local log (no document text)

    func log(_ line: String) {
        let formatter = ISO8601DateFormatter()
        let entry = "\(formatter.string(from: Date())) \(line)"
        logs.append(entry)
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
        UserDefaults.standard.set(logs, forKey: logKey)
    }

    func clearLogs() {
        logs = []
        UserDefaults.standard.removeObject(forKey: logKey)
    }

    #if DEBUG
    /// Debug-only entry points for XCUITest: reset state or import a fixture without
    /// driving the system document picker. These hooks never run in Release builds.
    private func applyUITestLaunchEnvironmentIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        if env["EZSHEET_UI_TEST_RESET"] == "1" {
            if let summaries = try? store.listSubjects() {
                for summary in summaries {
                    try? store.deleteSubject(id: summary.subject.id)
                }
            }
            let fresh = ReadingSettings()
            updateSettings(fresh)
            clearLogs()
            lastSyncMessage = nil
            lastError = nil
            phase = .idle
            showImportFlow = false
            refresh()
        }
        if let encoded = env["EZSHEET_UI_TEST_IMPORT_BASE64"],
           let data = Data(base64Encoded: encoded) {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ezsheet-import", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("ui-test-fixture.docx")
            try? data.write(to: url)
            beginImport(url: url)
        } else if let path = env["EZSHEET_UI_TEST_IMPORT_PATH"],
                  FileManager.default.fileExists(atPath: path) {
            beginImport(url: URL(fileURLWithPath: path))
        }
    }
    #endif
}
