import Foundation
import EZSheetCore
import EZSheetStore

public protocol SyncTransport: Sendable {
    /// Transfers a bundle and returns the watch acknowledgement.
    func transfer(_ bundle: OutboundBundle) async throws -> WatchAck
    /// Lightweight application context: active subject id/revision only.
    func updateApplicationContext(_ context: [String: String]) async throws
}

public struct SyncOperationResult: Equatable, Sendable {
    public var subjectId: String
    public var acknowledged: Bool
    public var revision: Int?
    public var error: String?

    public init(subjectId: String, acknowledged: Bool, revision: Int? = nil, error: String? = nil) {
        self.subjectId = subjectId
        self.acknowledged = acknowledged
        self.revision = revision
        self.error = error
    }
}

private struct RejectedAckError: Error {
    let syncError: SyncError
}

public actor SyncEngine {
    private let store: EZSheetStore
    private let transport: SyncTransport
    private let maxAttempts: Int
    private let retryDelayNanoseconds: UInt64
    private let buildDirectory: URL?
    private let log: (@Sendable (String) -> Void)?

    public init(
        store: EZSheetStore,
        transport: SyncTransport,
        maxAttempts: Int = 3,
        retryDelayNanoseconds: UInt64 = 800_000_000,
        buildDirectory: URL? = nil,
        log: (@Sendable (String) -> Void)? = nil
    ) {
        self.store = store
        self.transport = transport
        self.maxAttempts = max(1, maxAttempts)
        self.retryDelayNanoseconds = retryDelayNanoseconds
        self.buildDirectory = buildDirectory
        self.log = log
    }

    /// Full sync for a subject: snapshot → bundle → transfer → ack handling, with retries.
    @discardableResult
    public func sync(subjectId: String) async throws -> WatchAck {
        try Task.checkCancellation()
        let snapshot = try store.snapshot(subjectId: subjectId)
        var assetData: [String: Data] = [:]
        for meta in snapshot.assets {
            guard let data = try store.assetData(subjectId: subjectId, assetId: meta.id) else {
                throw SyncError.missingFile("asset \(meta.id)")
            }
            assetData[meta.id] = data
        }
        let built = try SyncBundleCodec.build(
            snapshot: snapshot,
            assetData: assetData,
            baseDirectory: buildDirectory
        )
        defer {
            try? FileManager.default.removeItem(at: built.fileURL)
        }
        let outbound = OutboundBundle(
            subjectId: snapshot.subject.id,
            revision: snapshot.subject.revision,
            contentHash: snapshot.subject.contentHash,
            fileURL: built.fileURL,
            byteCount: built.byteCount
        )

        // Lightweight notification only; content travels in the file bundle.
        try? await transport.updateApplicationContext([
            "activeSubjectId": outbound.subjectId,
            "activeRevision": String(outbound.revision),
            "activeContentHash": outbound.contentHash
        ])

        var lastError: Error?
        for attempt in 1...maxAttempts {
            try Task.checkCancellation()
            do {
                let ack = try await transport.transfer(outbound)
                if let code = ack.errorCode, !ack.installed {
                    try? store.markSyncError(subjectId: subjectId, message: ack.message ?? code)
                    log?("sync \(subjectId) rev \(outbound.revision) rejected: \(code)")
                    throw RejectedAckError(syncError: SyncError.transport(ack.message ?? code))
                }
                _ = try applyAck(ack)
                log?("sync \(subjectId) rev \(outbound.revision) ack rev \(ack.revision)")
                return ack
            } catch is CancellationError {
                try? store.markSyncPending(subjectId: subjectId)
                throw SyncError.cancelled
            } catch let rejected as RejectedAckError {
                throw rejected.syncError
            } catch {
                lastError = error
                log?("sync \(subjectId) attempt \(attempt) failed: \(error.localizedDescription)")
                if let syncError = error as? SyncError, !syncError.isRetryable {
                    break
                }
                if attempt < maxAttempts {
                    if retryDelayNanoseconds > 0 {
                        try? await Task.sleep(nanoseconds: retryDelayNanoseconds * UInt64(attempt))
                    }
                    continue
                }
            }
        }
        let message = lastError?.localizedDescription ?? "неизвестная ошибка"
        try? store.markSyncError(subjectId: subjectId, message: message)
        if let syncError = lastError as? SyncError { throw syncError }
        throw SyncError.transport(message)
    }

    /// Processes an acknowledgement. Stale acknowledgements are ignored, duplicate ones are idempotent.
    @discardableResult
    public func applyAck(_ ack: WatchAck) throws -> Bool {
        guard !ack.subjectId.isEmpty else { return false }
        guard let subject = try? store.fetchSubject(ack.subjectId) else { return false }
        if !ack.installed || ack.errorCode != nil {
            try? store.markSyncError(subjectId: ack.subjectId, message: ack.message ?? ack.errorCode ?? "ошибка установки")
            return false
        }
        let confirmed = max(ack.revision, ack.watchRevision ?? 0)
        if confirmed >= subject.revision {
            try store.markSynced(subjectId: ack.subjectId, revision: confirmed)
            return true
        } else {
            // Acknowledgement belongs to an older transfer; keep current revision pending.
            try store.markSyncPending(subjectId: ack.subjectId)
            return false
        }
    }

    /// Syncs every subject that is not currently up to date on the watch.
    public func syncPendingSubjects() async -> [SyncOperationResult] {
        let subjects = (try? store.listSubjects()) ?? []
        var results: [SyncOperationResult] = []
        for summary in subjects {
            if summary.sync.status == .synced && !summary.isStaleOnWatch { continue }
            if Task.isCancelled { break }
            do {
                let ack = try await sync(subjectId: summary.subject.id)
                let state = try? store.syncState(subjectId: summary.subject.id)
                results.append(SyncOperationResult(
                    subjectId: summary.subject.id,
                    acknowledged: state?.status == .synced,
                    revision: ack.watchRevision ?? ack.revision
                ))
            } catch {
                results.append(SyncOperationResult(
                    subjectId: summary.subject.id,
                    acknowledged: false,
                    error: error.localizedDescription
                ))
            }
        }
        return results
    }
}

/// Watch-side coordinator: validates/installs a received bundle and sends an acknowledgement.
public actor WatchSyncService {
    private let installer: WatchBundleInstaller
    private let sendAck: @Sendable (WatchAck) async -> Void

    public init(
        installer: WatchBundleInstaller,
        sendAck: @escaping @Sendable (WatchAck) async -> Void
    ) {
        self.installer = installer
        self.sendAck = sendAck
    }

    @discardableResult
    public func receive(bundleURL: URL, expectedSubjectId: String? = nil) async -> WatchAck {
        do {
            let outcome = try installer.install(bundleURL: bundleURL, expectedSubjectId: expectedSubjectId)
            let manifest = try SyncBundleCodec.peekManifest(bundleURL: bundleURL)
            let ack = installer.acknowledge(outcome, manifest: manifest)
            await sendAck(ack)
            return ack
        } catch {
            let ack = installer.errorAck(bundleURL: bundleURL, error: error)
            await sendAck(ack)
            return ack
        }
    }
}
