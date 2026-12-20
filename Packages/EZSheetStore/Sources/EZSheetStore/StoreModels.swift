import Foundation
import EZSheetCore

public struct Subject: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var colorHex: String
    public var createdAt: Date
    public var updatedAt: Date
    public var revision: Int
    public var contentHash: String
    /// Document footnotes/endnotes referenced by `InlineSpan.footnoteId`.
    public var footnotes: [Footnote]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        colorHex: String = "#2F6FED",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        revision: Int = 1,
        contentHash: String = "",
        footnotes: [Footnote] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.colorHex = colorHex
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
        self.contentHash = contentHash
        self.footnotes = footnotes
    }
}

public enum SyncStatus: String, Codable, Equatable, Sendable {
    case notSynced = "not_synced"
    case pending
    case synced
    case error

    public var title: String {
        switch self {
        case .notSynced: return EZL("Не синхронизировано")
        case .pending: return EZL("Ожидает")
        case .synced: return EZL("На часах")
        case .error: return EZL("Ошибка")
        }
    }
}

public struct WatchSyncState: Codable, Equatable, Sendable {
    public var subjectId: String
    public var watchRevision: Int?
    public var remoteRevision: Int?
    public var status: SyncStatus
    public var lastSyncedAt: Date?
    public var lastError: String?

    public init(
        subjectId: String,
        watchRevision: Int? = nil,
        remoteRevision: Int? = nil,
        status: SyncStatus = .notSynced,
        lastSyncedAt: Date? = nil,
        lastError: String? = nil
    ) {
        self.subjectId = subjectId
        self.watchRevision = watchRevision
        self.remoteRevision = remoteRevision
        self.status = status
        self.lastSyncedAt = lastSyncedAt
        self.lastError = lastError
    }
}

public struct SubjectSummary: Identifiable, Equatable, Sendable {
    public var subject: Subject
    public var topicCount: Int
    public var sync: WatchSyncState

    public var id: String { subject.id }

    public init(subject: Subject, topicCount: Int, sync: WatchSyncState) {
        self.subject = subject
        self.topicCount = topicCount
        self.sync = sync
    }

    public var isStaleOnWatch: Bool {
        guard let remote = sync.remoteRevision, let local = sync.watchRevision else { return false }
        return remote > local
    }
}

public struct TopicSummary: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var subjectId: String
    public var ordinal: Int
    public var title: String
    public var metadata: String?
    public var isManual: Bool

    public init(id: String, subjectId: String, ordinal: Int, title: String, metadata: String?, isManual: Bool) {
        self.id = id
        self.subjectId = subjectId
        self.ordinal = ordinal
        self.title = title
        self.metadata = metadata
        self.isManual = isManual
    }

    public var shortTitle: String {
        Topic(id: id, ordinal: ordinal, title: title, metadata: metadata, isManual: isManual).shortTitle
    }
}

public struct ImportRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var subjectId: String
    public var fileName: String
    public var sourceSHA256: String
    public var parserVersion: String
    public var importedAt: Date
    public var stats: ParseStats
    public var diagnostics: [Diagnostic]

    public init(
        id: String,
        subjectId: String,
        fileName: String,
        sourceSHA256: String,
        parserVersion: String,
        importedAt: Date,
        stats: ParseStats,
        diagnostics: [Diagnostic]
    ) {
        self.id = id
        self.subjectId = subjectId
        self.fileName = fileName
        self.sourceSHA256 = sourceSHA256
        self.parserVersion = parserVersion
        self.importedAt = importedAt
        self.stats = stats
        self.diagnostics = diagnostics
    }
}

public struct ImportMatch: Equatable, Sendable {
    public var subjectId: String
    public var subjectTitle: String
    public var showsExactHashMatch: Bool
    public var lastFileName: String
    public var lastImportedAt: Date

    public init(subjectId: String, subjectTitle: String, showsExactHashMatch: Bool, lastFileName: String, lastImportedAt: Date) {
        self.subjectId = subjectId
        self.subjectTitle = subjectTitle
        self.showsExactHashMatch = showsExactHashMatch
        self.lastFileName = lastFileName
        self.lastImportedAt = lastImportedAt
    }
}

public struct SubjectSnapshot: Codable, Equatable, Sendable {
    public var subject: Subject
    public var topics: [Topic]
    public var assets: [AssetMeta]

    public init(subject: Subject, topics: [Topic], assets: [AssetMeta]) {
        self.subject = subject
        self.topics = topics
        self.assets = assets
    }
}

public struct StorageSummary: Equatable, Sendable {
    public var subjectCount: Int
    public var topicCount: Int
    public var assetCount: Int
    public var topicBytes: Int
    public var assetBytes: Int
    public var totalBytes: Int

    public init(subjectCount: Int = 0, topicCount: Int = 0, assetCount: Int = 0, topicBytes: Int = 0, assetBytes: Int = 0, totalBytes: Int = 0) {
        self.subjectCount = subjectCount
        self.topicCount = topicCount
        self.assetCount = assetCount
        self.topicBytes = topicBytes
        self.assetBytes = assetBytes
        self.totalBytes = totalBytes
    }
}

public enum StoreError: Error, LocalizedError, Equatable, Sendable {
    case sqlite(String)
    case notFound(String)
    case readOnlyTopic
    case invalidInput(String)

    public var errorDescription: String? {
        switch self {
        case .sqlite(let message): return EZLF("Ошибка хранилища: %@", message)
        case .notFound(let what): return EZLF("Не найдено: %@", EZL(what))
        case .readOnlyTopic: return EZL("Импортированный вопрос доступен только для чтения.")
        case .invalidInput(let message): return EZL(message)
        }
    }
}
