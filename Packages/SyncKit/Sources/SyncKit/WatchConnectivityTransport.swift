import Foundation
import EZSheetCore
import EZSheetStore

public enum AckDictionary {
    public static func encode(_ ack: WatchAck) -> [String: Any] {
        var dict: [String: Any] = [
            "type": "ezsheet.ack",
            "subjectId": ack.subjectId,
            "revision": ack.revision,
            "contentHash": ack.contentHash,
            "installed": ack.installed
        ]
        if let watchRevision = ack.watchRevision { dict["watchRevision"] = watchRevision }
        if let errorCode = ack.errorCode { dict["errorCode"] = errorCode }
        if let message = ack.message { dict["message"] = message }
        return dict
    }

    public static func decode(_ dict: [String: Any]) -> WatchAck? {
        if let type = dict["type"] as? String, type != "ezsheet.ack" { return nil }
        guard let subjectId = dict["subjectId"] as? String,
              let revision = intValue(dict["revision"]),
              let contentHash = dict["contentHash"] as? String,
              let installed = boolValue(dict["installed"]) else {
            return nil
        }
        return WatchAck(
            subjectId: subjectId,
            revision: revision,
            contentHash: contentHash,
            installed: installed,
            watchRevision: intValue(dict["watchRevision"]),
            errorCode: dict["errorCode"] as? String,
            message: dict["message"] as? String
        )
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let number = raw as? NSNumber { return number.intValue }
        return nil
    }

    private static func boolValue(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool { return value }
        if let number = raw as? NSNumber { return number.boolValue }
        return nil
    }

    /// Builds an acknowledgement keyed by the transfer metadata even when the bundle cannot be opened.
    public static func errorAck(error: Error, metadata: [String: Any]) -> WatchAck {
        let subjectId = metadata["subjectId"] as? String ?? ""
        let contentHash = metadata["contentHash"] as? String ?? ""
        let revision = (metadata["revision"] as? Int)
            ?? (metadata["revision"] as? NSNumber)?.intValue
            ?? 0
        let code = (error as? SyncError)?.code ?? "invalid_bundle"
        return WatchAck(
            subjectId: subjectId,
            revision: revision,
            contentHash: contentHash,
            installed: false,
            errorCode: code,
            message: error.localizedDescription
        )
    }

    /// Fills acknowledgement identifiers from file-transfer metadata when the bundle could not
    /// be parsed (for example a corrupt ZIP has no readable manifest).
    public static func fillMissingMetadata(_ ack: WatchAck, metadata: [String: Any]) -> WatchAck {
        guard ack.subjectId.isEmpty || ack.revision == 0 || ack.contentHash.isEmpty,
              let subjectId = metadata["subjectId"] as? String,
              let contentHash = metadata["contentHash"] as? String,
              !subjectId.isEmpty, !contentHash.isEmpty,
              let revision = intValue(metadata["revision"]), revision > 0 else {
            return ack
        }
        var filled = ack
        if filled.subjectId.isEmpty { filled.subjectId = subjectId }
        if filled.revision == 0 { filled.revision = revision }
        if filled.contentHash.isEmpty { filled.contentHash = contentHash }
        return filled
    }
}

#if os(iOS)
import WatchConnectivity

/// iPhone side of WatchConnectivity: transfers bundle files and awaits watch acknowledgements.
public final class PhoneWatchSyncTransport: NSObject, SyncTransport, WCSessionDelegate, @unchecked Sendable {
    private let session: WCSession?
    private let lock = NSLock()
    private var activationWaiters: [CheckedContinuation<Void, Error>] = []
    private var pendingAcks: [String: [CheckedContinuation<WatchAck, Error>]] = [:]
    private var pendingTimeouts: [String: Task<Void, Never>] = [:]
    private let ackTimeoutNanoseconds: UInt64
    /// Called when WatchConnectivity reports that a paired watch became available.
    public var onWatchAvailabilityChanged: (@Sendable () -> Void)?

    public init(ackTimeoutNanoseconds: UInt64 = 30_000_000_000) {
        self.ackTimeoutNanoseconds = ackTimeoutNanoseconds
        self.session = WCSession.isSupported() ? WCSession.default : nil
        super.init()
        if let session {
            session.delegate = self
            session.activate()
        }
    }

    /// True when an activated paired watch with the companion app installed can receive bundles.
    public var canAutoSync: Bool {
        guard let session, session.activationState == .activated else { return false }
        return session.isPaired && session.isWatchAppInstalled
    }

    private static func key(subjectId: String, revision: Int, contentHash: String) -> String {
        "\(subjectId)|\(revision)|\(contentHash)"
    }

    private func ensureActivated() async throws {
        guard let session else {
            throw SyncError.transport("WatchConnectivity недоступен на этом устройстве")
        }
        if session.activationState == .activated { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            if session.activationState == .activated {
                lock.unlock()
                continuation.resume()
                return
            }
            activationWaiters.append(continuation)
            lock.unlock()
            // If a previous activation attempt failed, retry instead of waiting forever.
            if session.activationState == .notActivated {
                session.activate()
            }
        }
    }

    public func updateApplicationContext(_ context: [String: String]) async throws {
        try await ensureActivated()
        guard let session else { throw SyncError.transport("WatchConnectivity недоступен") }
        do {
            try session.updateApplicationContext(context)
        } catch {
            throw Self.mapWatchConnectivityError(error)
        }
    }

    private static func mapWatchConnectivityError(_ error: Error) -> SyncError {
        let nsError = error as NSError
        return SyncError.fromWatchConnectivity(
            domain: nsError.domain,
            code: nsError.code,
            message: error.localizedDescription
        )
    }

    public func transfer(_ bundle: OutboundBundle) async throws -> WatchAck {
        try Task.checkCancellation()
        try await ensureActivated()
        guard let session else { throw SyncError.transport("WatchConnectivity недоступен") }
        guard session.isPaired else {
            throw SyncError.transport("Apple Watch не сопряжены с iPhone")
        }
        guard session.isWatchAppInstalled else {
            throw SyncError.watchAppNotInstalled
        }
        let key = Self.key(subjectId: bundle.subjectId, revision: bundle.revision, contentHash: bundle.contentHash)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<WatchAck, Error>) in
                lock.lock()
                if pendingAcks[key] != nil {
                    // Coalesce concurrent requests for the same revision instead of dropping one.
                    pendingAcks[key]?.append(continuation)
                    lock.unlock()
                    return
                }
                pendingAcks[key] = [continuation]
                let timeout = Task { [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(nanoseconds: self.ackTimeoutNanoseconds)
                    if Task.isCancelled { return }
                    self.finishPending(key: key, result: .failure(SyncError.ackTimeout))
                }
                pendingTimeouts[key] = timeout
                lock.unlock()

                let metadata: [String: Any] = [
                    "type": "ezsheet.bundle",
                    "subjectId": bundle.subjectId,
                    "revision": bundle.revision,
                    "contentHash": bundle.contentHash
                ]
                _ = session.transferFile(bundle.fileURL, metadata: metadata)
            }
        } onCancel: {
            self.finishPending(key: key, result: .failure(SyncError.cancelled))
        }
    }

    private func finishPending(key: String, result: Result<WatchAck, Error>) {
        lock.lock()
        let continuations = pendingAcks.removeValue(forKey: key) ?? []
        let timeout = pendingTimeouts.removeValue(forKey: key)
        lock.unlock()
        timeout?.cancel()
        guard !continuations.isEmpty else { return }
        for continuation in continuations {
            switch result {
            case .success(let ack): continuation.resume(returning: ack)
            case .failure(let error): continuation.resume(throwing: error)
            }
        }
    }

    private func handleAckDictionary(_ dict: [String: Any]) {
        guard let ack = AckDictionary.decode(dict) else { return }
        let key = Self.key(subjectId: ack.subjectId, revision: ack.revision, contentHash: ack.contentHash)
        finishPending(key: key, result: .success(ack))
    }

    public func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        lock.lock()
        let waiters = activationWaiters
        activationWaiters.removeAll()
        lock.unlock()
        for waiter in waiters {
            if activationState == .activated && error == nil {
                waiter.resume()
            } else {
                waiter.resume(throwing: SyncError.transport(error?.localizedDescription ?? "Не удалось активировать WatchConnectivity"))
            }
        }
        if activationState == .activated && canAutoSync {
            onWatchAvailabilityChanged?()
        }
    }

    public func sessionDidBecomeInactive(_ session: WCSession) {}

    public func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    public func sessionWatchStateDidChange(_ session: WCSession) {
        if canAutoSync {
            onWatchAvailabilityChanged?()
        }
    }

    public func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleAckDictionary(message)
    }

    public func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        handleAckDictionary(message)
        replyHandler(["type": "ezsheet.ack.received"])
    }

    public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handleAckDictionary(userInfo)
    }

    public func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard let error else { return }
        let metadata = fileTransfer.file.metadata ?? [:]
        guard let subjectId = metadata["subjectId"] as? String,
              let contentHash = metadata["contentHash"] as? String,
              let revision = (metadata["revision"] as? Int) ?? (metadata["revision"] as? NSNumber)?.intValue else { return }
        let key = Self.key(subjectId: subjectId, revision: revision, contentHash: contentHash)
        finishPending(key: key, result: .failure(Self.mapWatchConnectivityError(error)))
    }
}
#endif

#if os(watchOS)
import WatchConnectivity

/// Watch side of WatchConnectivity: copies incoming bundle files and sends acknowledgements.
public final class WatchConnectivityBridge: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let session: WCSession?
    private let onBundle: @Sendable (URL) -> WatchAck
    private let onContext: (@Sendable ([String: String]) -> Void)?
    private let lock = NSLock()
    private var pendingAcks: [[String: Any]] = []

    public init(
        onContext: (@Sendable ([String: String]) -> Void)? = nil,
        onBundle: @escaping @Sendable (URL) -> WatchAck
    ) {
        self.onContext = onContext
        self.onBundle = onBundle
        self.session = WCSession.isSupported() ? WCSession.default : nil
        super.init()
        if let session {
            session.delegate = self
            session.activate()
        }
    }

    public func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let activated = activationState == .activated && error == nil
        var queued: [[String: Any]] = []
        if activated {
            lock.lock()
            queued = pendingAcks
            pendingAcks.removeAll()
            lock.unlock()
        }
        for dict in queued { deliver(dict) }
        if activated {
            let context = Self.stringContext(session.applicationContext)
            if !context.isEmpty { onContext?(context) }
        }
    }

    public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let context = Self.stringContext(applicationContext)
        if !context.isEmpty { onContext?(context) }
    }

    private static func stringContext(_ dict: [String: Any]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in dict {
            if let string = value as? String {
                result[key] = string
            } else if let number = value as? NSNumber {
                result[key] = number.stringValue
            } else if let number = value as? Int {
                result[key] = String(number)
            }
        }
        return result
    }

    public func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The system deletes the incoming file after this delegate returns, so copy it first.
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ezsheet-incoming", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let copyURL = tempDir.appendingPathComponent("bundle-\(UUID().uuidString.lowercased()).zip")
        let metadata = file.metadata ?? [:]
        do {
            try FileManager.default.copyItem(at: file.fileURL, to: copyURL)
        } catch {
            let error = SyncError.invalidBundle("не удалось скопировать входящий бандл")
            sendAck(AckDictionary.errorAck(error: error, metadata: metadata))
            return
        }
        // Process synchronously while the background delegate callback is still alive.
        // If the watch app is woken in the background, deferring this to an unstructured
        // Task can be suspended before the acknowledgement is queued.
        let ack = AckDictionary.fillMissingMetadata(onBundle(copyURL), metadata: metadata)
        try? FileManager.default.removeItem(at: copyURL)
        sendAck(ack)
    }

    public func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        replyHandler(["type": "ezsheet.ack.received"])
    }

    public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {}

    private func sendAck(_ ack: WatchAck) {
        let dict = AckDictionary.encode(ack)
        lock.lock()
        let canSend = session?.activationState == .activated
        if !canSend { pendingAcks.append(dict) }
        lock.unlock()
        guard canSend else { return }
        deliver(dict)
    }

    private func deliver(_ dict: [String: Any]) {
        guard let session, session.activationState == .activated else { return }
        // Queue the acknowledgement durably first. transferUserInfo is persisted by the
        // system even if the watch app is suspended or terminated right after the callback.
        session.transferUserInfo(dict)
        if session.isReachable {
            session.sendMessage(dict, replyHandler: nil, errorHandler: nil)
        }
    }
}
#endif
