import Foundation
import EZSheetCore
import EZSheetStore

public struct DiskSpaceProvider: Sendable {
    public let availableBytes: @Sendable (URL) -> Int64?

    public init(availableBytes: @escaping @Sendable (URL) -> Int64?) {
        self.availableBytes = availableBytes
    }

    public static let system = DiskSpaceProvider { url in
        #if !os(watchOS)
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage {
            return Int64(available)
        }
        #endif
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let available = values.volumeAvailableCapacity {
            return Int64(available)
        }
        return nil
    }
}

/// Validates and atomically installs a watch bundle into the local store.
public final class WatchBundleInstaller: @unchecked Sendable {
    private let store: EZSheetStore
    private let limits: SyncLimits
    private let diskSpace: DiskSpaceProvider
    private let stagingRoot: URL
    private let installLock = NSLock()

    public init(
        store: EZSheetStore,
        limits: SyncLimits = .default,
        diskSpace: DiskSpaceProvider = .system,
        stagingRoot: URL? = nil
    ) {
        self.store = store
        self.limits = limits
        self.diskSpace = diskSpace
        if let stagingRoot {
            self.stagingRoot = stagingRoot
        } else {
            self.stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ezsheet-watch-staging", isDirectory: true)
        }
    }

    public func cleanStaging() {
        try? FileManager.default.removeItem(at: stagingRoot)
    }

    @discardableResult
    public func install(bundleURL: URL, expectedSubjectId: String? = nil) throws -> ReceiveOutcome {
        installLock.lock()
        defer { installLock.unlock() }
        try Task.checkCancellation()

        // Read just the manifest first to evaluate revisions/disk space before full validation.
        let validated = try SyncBundleCodec.validate(bundleURL: bundleURL, limits: limits, expectedSubjectId: expectedSubjectId)
        let manifest = validated.manifest

        let existingSubject = try? store.fetchSubject(manifest.subjectId)
        let existingState = existingSubject == nil ? nil : try? store.syncState(subjectId: manifest.subjectId)
        if let existingSubject {
            let localRevision = existingState?.watchRevision ?? existingSubject.revision
            if manifest.revision < localRevision {
                return .stale(localRevision: localRevision, remoteRevision: manifest.revision)
            }
            if manifest.revision == localRevision {
                if manifest.contentHash == existingSubject.contentHash {
                    try? store.markSynced(subjectId: manifest.subjectId, revision: manifest.revision)
                    return .alreadyInstalled(revision: localRevision)
                } else {
                    return .conflict(revision: manifest.revision)
                }
            }
        }

        // Stage on disk, verify enough free space, then commit store transaction.
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let stageDir = stagingRoot.appendingPathComponent("stage-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stageDir) }

        let needed = Int64(validated.manifest.totalUncompressedBytes)
        if let available = diskSpace.availableBytes(stagingRoot), available < needed {
            throw SyncError.insufficientSpace(needed: needed, available: available)
        }

        let stagedAssetDir = stageDir.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedAssetDir, withIntermediateDirectories: true)
        for (id, data) in validated.assetData {
            let fileURL = stagedAssetDir.appendingPathComponent(SyncBundleCodec.sanitizeSegment(id))
            try data.write(to: fileURL, options: .atomic)
        }
        let stagedTopicsDir = stageDir.appendingPathComponent("topics", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedTopicsDir, withIntermediateDirectories: true)
        let snapshotJSON = try CanonicalJSON.encode(validated.snapshot)
        try snapshotJSON.write(to: stagedTopicsDir.appendingPathComponent("snapshot.json"), options: .atomic)

        try Task.checkCancellation()
        try store.installSnapshot(
            validated.snapshot,
            assetData: validated.assetData,
            remoteRevision: manifest.revision
        )
        return .installed(revision: manifest.revision)
    }

    public func acknowledge(_ outcome: ReceiveOutcome, manifest: BundleManifest) -> WatchAck {
        switch outcome {
        case .installed(let revision), .alreadyInstalled(let revision):
            return WatchAck(
                subjectId: manifest.subjectId,
                revision: manifest.revision,
                contentHash: manifest.contentHash,
                installed: true,
                watchRevision: revision
            )
        case .stale(let localRevision, let remoteRevision):
            return WatchAck(
                subjectId: manifest.subjectId,
                revision: remoteRevision,
                contentHash: manifest.contentHash,
                installed: true,
                watchRevision: localRevision,
                message: "stale"
            )
        case .conflict(let revision):
            return WatchAck(
                subjectId: manifest.subjectId,
                revision: revision,
                contentHash: manifest.contentHash,
                installed: false,
                watchRevision: revision,
                errorCode: SyncError.revisionConflict(revision).code,
                message: "revision_conflict"
            )
        }
    }

    public func errorAck(bundleURL: URL, error: Error) -> WatchAck {
        var subjectId = ""
        var revision = 0
        var contentHash = ""
        if let manifest = try? SyncBundleCodec.peekManifest(bundleURL: bundleURL) {
            subjectId = manifest.subjectId
            revision = manifest.revision
            contentHash = manifest.contentHash
        }
        let code: String
        if let syncError = error as? SyncError {
            code = syncError.code
        } else {
            code = "invalid_bundle"
        }
        return WatchAck(
            subjectId: subjectId,
            revision: revision,
            contentHash: contentHash,
            installed: false,
            errorCode: code,
            message: error.localizedDescription
        )
    }
}
