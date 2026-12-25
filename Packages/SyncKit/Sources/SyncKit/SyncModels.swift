import Foundation
import EZSheetCore
import EZSheetStore

public struct SyncLimits: Codable, Equatable, Sendable {
    public var maxCompressedBytes: Int
    public var maxUncompressedBytes: Int
    public var maxEntries: Int
    public var maxCompressionRatio: Double
    public var maxSingleFileBytes: Int

    public init(
        maxCompressedBytes: Int = 100 * 1024 * 1024,
        maxUncompressedBytes: Int = 200 * 1024 * 1024,
        maxEntries: Int = 4_000,
        maxCompressionRatio: Double = 100,
        maxSingleFileBytes: Int = 20 * 1024 * 1024
    ) {
        self.maxCompressedBytes = maxCompressedBytes
        self.maxUncompressedBytes = maxUncompressedBytes
        self.maxEntries = maxEntries
        self.maxCompressionRatio = maxCompressionRatio
        self.maxSingleFileBytes = maxSingleFileBytes
    }

    public static let `default` = SyncLimits()
}

public struct BundleTopicRef: Codable, Equatable, Sendable {
    public var id: String
    public var ordinal: Int
    public var title: String
    public var path: String
    public var sha256: String
    public var byteCount: Int

    public init(id: String, ordinal: Int, title: String, path: String, sha256: String, byteCount: Int) {
        self.id = id
        self.ordinal = ordinal
        self.title = title
        self.path = path
        self.sha256 = sha256
        self.byteCount = byteCount
    }
}

public struct BundleAssetRef: Codable, Equatable, Sendable {
    public var id: String
    public var sha256: String
    public var mime: String
    public var width: Int?
    public var height: Int?
    public var byteCount: Int
    public var fileName: String?
    public var path: String

    public init(meta: AssetMeta, path: String) {
        self.id = meta.id
        self.sha256 = meta.sha256
        self.mime = meta.mime
        self.width = meta.width
        self.height = meta.height
        self.byteCount = meta.byteCount
        self.fileName = meta.fileName
        self.path = path
    }

    public var meta: AssetMeta {
        AssetMeta(id: id, sha256: sha256, mime: mime, width: width, height: height, byteCount: byteCount, fileName: fileName)
    }
}

public struct BundleManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var bundleId: String
    public var subjectId: String
    public var revision: Int
    public var contentHash: String
    public var generatedAt: Date
    public var title: String
    public var subtitle: String?
    public var colorHex: String
    public var subjectCreatedAt: Date
    public var subjectUpdatedAt: Date
    public var topics: [BundleTopicRef]
    public var assets: [BundleAssetRef]
    public var footnotes: [Footnote]
    public var totalUncompressedBytes: Int

    public init(
        schemaVersion: Int = BundleManifest.currentSchemaVersion,
        bundleId: String,
        subjectId: String,
        revision: Int,
        contentHash: String,
        generatedAt: Date,
        title: String,
        subtitle: String?,
        colorHex: String,
        subjectCreatedAt: Date,
        subjectUpdatedAt: Date,
        topics: [BundleTopicRef],
        assets: [BundleAssetRef],
        footnotes: [Footnote] = [],
        totalUncompressedBytes: Int
    ) {
        self.schemaVersion = schemaVersion
        self.bundleId = bundleId
        self.subjectId = subjectId
        self.revision = revision
        self.contentHash = contentHash
        self.generatedAt = generatedAt
        self.title = title
        self.subtitle = subtitle
        self.colorHex = colorHex
        self.subjectCreatedAt = subjectCreatedAt
        self.subjectUpdatedAt = subjectUpdatedAt
        self.topics = topics
        self.assets = assets
        self.footnotes = footnotes
        self.totalUncompressedBytes = totalUncompressedBytes
    }

    public var subject: Subject {
        Subject(
            id: subjectId,
            title: title,
            subtitle: subtitle,
            colorHex: colorHex,
            createdAt: subjectCreatedAt,
            updatedAt: subjectUpdatedAt,
            revision: revision,
            contentHash: contentHash,
            footnotes: footnotes
        )
    }
}

public struct BuiltBundle: Sendable {
    public let bundleId: String
    public let fileURL: URL
    public let manifest: BundleManifest
    public let byteCount: Int
    public let directoryURL: URL

    public init(bundleId: String, fileURL: URL, manifest: BundleManifest, byteCount: Int, directoryURL: URL) {
        self.bundleId = bundleId
        self.fileURL = fileURL
        self.manifest = manifest
        self.byteCount = byteCount
        self.directoryURL = directoryURL
    }
}

public struct ValidatedBundle: Sendable {
    public let manifest: BundleManifest
    public let snapshot: SubjectSnapshot
    public let assetData: [String: Data]

    public init(manifest: BundleManifest, snapshot: SubjectSnapshot, assetData: [String: Data]) {
        self.manifest = manifest
        self.snapshot = snapshot
        self.assetData = assetData
    }
}

public struct OutboundBundle: Sendable {
    public let subjectId: String
    public let revision: Int
    public let contentHash: String
    public let fileURL: URL
    public let byteCount: Int

    public var metadata: [String: String] {
        [
            "subjectId": subjectId,
            "revision": String(revision),
            "contentHash": contentHash
        ]
    }

    public init(subjectId: String, revision: Int, contentHash: String, fileURL: URL, byteCount: Int) {
        self.subjectId = subjectId
        self.revision = revision
        self.contentHash = contentHash
        self.fileURL = fileURL
        self.byteCount = byteCount
    }
}

public struct WatchAck: Codable, Equatable, Sendable {
    public var subjectId: String
    public var revision: Int
    public var contentHash: String
    public var installed: Bool
    public var watchRevision: Int?
    public var errorCode: String?
    public var message: String?

    public init(
        subjectId: String,
        revision: Int,
        contentHash: String,
        installed: Bool,
        watchRevision: Int? = nil,
        errorCode: String? = nil,
        message: String? = nil
    ) {
        self.subjectId = subjectId
        self.revision = revision
        self.contentHash = contentHash
        self.installed = installed
        self.watchRevision = watchRevision
        self.errorCode = errorCode
        self.message = message
    }
}

public enum SyncError: Error, LocalizedError, Equatable, Sendable {
    case invalidBundle(String)
    case invalidManifest(String)
    case limitExceeded(String)
    case hashMismatch(String)
    case missingFile(String)
    case unexpectedFile(String)
    case staleRevision(remote: Int, local: Int)
    case revisionConflict(Int)
    case insufficientSpace(needed: Int64, available: Int64)
    case transport(String)
    case watchAppNotInstalled
    case ackTimeout
    case cancelled

    /// Maps WatchConnectivity failures to clear, actionable sync errors.
    /// `WCErrorDomain` code 7006 is `WCErrorCodeWatchAppNotInstalled`.
    public static func fromWatchConnectivity(domain: String, code: Int, message: String) -> SyncError {
        if domain == "WCErrorDomain", code == 7006 {
            return .watchAppNotInstalled
        }
        return .transport(message)
    }

    /// Whether `SyncEngine` should retry the operation after this error.
    public var isRetryable: Bool {
        switch self {
        case .watchAppNotInstalled, .cancelled:
            return false
        default:
            return true
        }
    }

    public var code: String {
        switch self {
        case .invalidBundle: return "invalid_bundle"
        case .invalidManifest: return "invalid_manifest"
        case .limitExceeded: return "limit_exceeded"
        case .hashMismatch: return "hash_mismatch"
        case .missingFile: return "missing_file"
        case .unexpectedFile: return "unexpected_file"
        case .staleRevision: return "stale_revision"
        case .revisionConflict: return "revision_conflict"
        case .insufficientSpace: return "insufficient_space"
        case .transport: return "transport_error"
        case .watchAppNotInstalled: return "watch_app_not_installed"
        case .ackTimeout: return "ack_timeout"
        case .cancelled: return "cancelled"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidBundle(let why): return EZLF("Некорректный бандл синхронизации: %@.", EZL(why))
        case .invalidManifest(let why): return EZLF("Некорректный манифест: %@.", EZL(why))
        case .limitExceeded(let what): return EZLF("Превышен лимит синхронизации: %@.", EZL(what))
        case .hashMismatch(let path): return EZLF("Хеш файла не совпадает: %@.", path)
        case .missingFile(let path): return EZLF("В бандле отсутствует файл: %@.", path)
        case .unexpectedFile(let path): return EZLF("Неожиданный файл в бандле: %@.", path)
        case .staleRevision(let remote, let local): return EZLF("Ревизия %ld устарела: на часах уже %ld.", remote, local)
        case .revisionConflict(let revision): return EZLF("Конфликт ревизии %ld: содержимое не совпадает.", revision)
        case .insufficientSpace(let needed, let available):
            return EZLF("Недостаточно места: нужно %ld байт, доступно %ld байт.", needed, available)
        case .transport(let message): return EZLF("Ошибка передачи: %@", message)
        case .watchAppNotInstalled:
            return EZL("Приложение OpenEZSheet не установлено на Apple Watch. Установите его на часы и повторите синхронизацию.")
        case .ackTimeout: return EZL("Часы не подтвердили установку вовремя.")
        case .cancelled: return EZL("Синхронизация отменена.")
        }
    }
}

public enum ReceiveOutcome: Equatable, Sendable {
    case installed(revision: Int)
    case alreadyInstalled(revision: Int)
    case stale(localRevision: Int, remoteRevision: Int)
    case conflict(revision: Int)

    public var ack: WatchAck? {
        switch self {
        case .installed(let revision), .alreadyInstalled(let revision):
            return WatchAck(subjectId: "", revision: revision, contentHash: "", installed: true, watchRevision: revision)
        case .stale(let local, let remote):
            return WatchAck(subjectId: "", revision: remote, contentHash: "", installed: true, watchRevision: local, message: "stale")
        case .conflict(let revision):
            return WatchAck(subjectId: "", revision: revision, contentHash: "", installed: false, errorCode: "revision_conflict")
        }
    }
}
