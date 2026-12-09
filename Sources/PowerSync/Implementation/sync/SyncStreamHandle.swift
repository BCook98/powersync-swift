import Foundation

/// One `/sync/stream` response, owned from the moment it is requested until it is closed.
///
/// Closing cancels the transport's request directly. It does not depend on a task being cancelled while it
/// awaits the next byte, nor on every reference to the response being dropped: a response whose reader is
/// suspended, buffered, or retained somewhere else is closed the same way. A handle that is closed before the
/// transport attached its request cancels that request as soon as it is attached.
final class SyncStreamHandle: Sendable {
    private struct State {
        var closed = false
        var cancel: (@Sendable () -> Void)?
        var onClose: (@Sendable () -> Void)?
        var establishedAt: Date?
        var expectsMetrics = false
        var networkProtocol: SyncStreamProtocol?
    }

    private let state = Mutex(State())
    private let metrics: (stream: AsyncStream<SyncStreamProtocol>, continuation: AsyncStream<SyncStreamProtocol>.Continuation) = {
        var continuation: AsyncStream<SyncStreamProtocol>.Continuation!
        let stream = AsyncStream<SyncStreamProtocol>(bufferingPolicy: .bufferingNewest(1)) { continuation = $0 }
        return (stream, continuation)
    }()

    /// The transport will report the protocol of this request when the request ends.
    func expectProtocolMetrics() {
        state.withLock { $0.expectsMetrics = true }
    }

    /// Records the protocol the request travelled over.
    func recordProtocol(_ networkProtocol: SyncStreamProtocol) {
        let first = state.withLock { state -> Bool in
            if state.networkProtocol != nil { return false }
            state.networkProtocol = networkProtocol
            return true
        }
        if first {
            metrics.continuation.yield(networkProtocol)
            metrics.continuation.finish()
        }
    }

    /// The protocol of the request: what the transport reported, waiting up to `timeout` for a transport that reports
    /// it when the request ends. Nil when the transport reports none.
    func protocolAfterClose(timeout: TimeInterval) async -> SyncStreamProtocol? {
        let (known, expected) = state.withLock { ($0.networkProtocol, $0.expectsMetrics) }
        if let known { return known }
        guard expected else { return nil }
        return await withTaskGroup(of: SyncStreamProtocol?.self) { group in
            group.addTask {
                for await networkProtocol in self.metrics.stream { return networkProtocol }
                return nil
            }
            group.addTask {
                try? await sleepForSeconds(seconds: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Lets the transport register how to cancel the request it created for this handle.
    func attach(cancel: @escaping @Sendable () -> Void) {
        let runNow: Bool = state.withLock { state in
            if state.closed { return true }
            state.cancel = cancel
            return false
        }
        if runNow {
            cancel()
        }
    }

    var isClosed: Bool {
        state.withLock { $0.closed }
    }

    /// Seconds since the response was established, or nil when it never was.
    var lifetime: TimeInterval? {
        state.withLock { $0.establishedAt }.map { Date().timeIntervalSince($0) }
    }

    fileprivate func markEstablished(onClose: @escaping @Sendable () -> Void) {
        let alreadyClosed: Bool = state.withLock { state in
            if state.closed { return true }
            state.establishedAt = Date()
            state.onClose = onClose
            return false
        }
        if alreadyClosed {
            onClose()
        }
    }

    /// Cancels the request and releases the handle's claim on the connection. Idempotent.
    func close() {
        let (cancel, onClose): ((@Sendable () -> Void)?, (@Sendable () -> Void)?) = state.withLock { state in
            if state.closed { return (nil, nil) }
            state.closed = true
            let result = (state.cancel, state.onClose)
            state.cancel = nil
            state.onClose = nil
            return result
        }
        cancel?()
        onClose?()
    }
}

/// The established responses of one connection that have not been closed yet.
///
/// A connection has exactly one live response while an iteration runs, and none between iterations. The ledger
/// counts them so that a response which outlived its iteration is visible, and closes it before the next one starts.
final class SyncStreamLedger: Sendable {
    private let open = Mutex<[ObjectIdentifier: SyncStreamHandle]>([:])

    /// Closes every response still open and returns how many there were.
    @discardableResult
    func closeAll() -> Int {
        let stale = open.withLock { open -> [SyncStreamHandle] in
            let handles = Array(open.values)
            open.removeAll()
            return handles
        }
        for handle in stale {
            handle.close()
        }
        return stale.count
    }

    /// Registers an established response and returns how many responses are open including it.
    func register(_ handle: SyncStreamHandle) -> Int {
        let id = ObjectIdentifier(handle)
        let count = open.withLock { open in
            open[id] = handle
            return open.count
        }
        handle.markEstablished { [weak self] in
            self?.open.withLock { _ = $0.removeValue(forKey: id) }
        }
        return count
    }

    var openCount: Int {
        open.withLock { $0.count }
    }
}
