import Foundation

/// Why a sync iteration (and with it its `/sync/stream` response) ended. The values are a closed list:
/// they are safe to use as telemetry attribute values.
public enum SyncStreamEndReason: String, Sendable, CaseIterable {
    /// The credentials were refreshed ahead of their expiry and the stream restarts with the new token.
    case tokenRefreshed = "token_refreshed"
    /// The service reported the token as expired.
    case tokenExpired = "token_expired"
    /// The set of subscribed sync streams changed, or one of the subscriptions expired.
    case subscriptionsChanged = "subscriptions_changed"
    /// The service ended the response.
    case serviceEnded = "service_ended"
    /// The core extension closed the iteration for another reason, such as a checksum failure.
    case coreClosed = "core_closed"
    /// The core extension or the checkpoint validation rejected a line from the service.
    case protocolError = "protocol_error"
    /// The connection failed, timed out or ended in the middle of a line.
    case transportError = "transport_error"
    /// The response was established but delivered no line, keepalives included, for the stream stall timeout, so the
    /// client closed it and reconnected.
    case streamStalled = "stream_stalled"
    /// The checkpoint request that seeds the connection failed.
    case checkpointRequestFailed = "checkpoint_request_failed"
    /// The service answered the stream request with an error status or an unexpected body.
    case serviceRefused = "service_refused"
    /// The connection was disconnected, or its task was cancelled.
    case cancelled
    /// Any other error.
    case otherError = "other_error"
}

/// The HTTP protocol a `/sync/stream` response travelled over. The values are a closed list.
public enum SyncStreamProtocol: String, Sendable, CaseIterable {
    case h3
    case h2
    case http11 = "http/1.1"
    case other

    /// Maps `URLSessionTaskTransactionMetrics.networkProtocolName` (an ALPN identifier such as `h3`, `h2` or
    /// `http/1.1`) to the closed list. Returns nil when the transport reported no protocol.
    public init?(networkProtocolName name: String?) {
        guard let name, !name.isEmpty else { return nil }
        switch name.lowercased() {
        case "h3": self = .h3
        case "h2": self = .h2
        case "http/1.1": self = .http11
        default: self = .other
        }
    }
}

/// A `/sync/stream` response was established.
public struct SyncStreamStarted: Sendable, Equatable {
    /// How many `/sync/stream` requests were running when this one was established, itself included. With a
    /// `URLSession` transport this counts the session's running data tasks, so it is greater than one when a
    /// request survived the explicit close of its iteration, or belongs to another client on the same session.
    /// With another transport it counts the responses of this connection that were not closed.
    public let openStreams: Int

    /// Why the iteration before this one ended, or `nil` for the first iteration of the connection.
    public let startedAfter: SyncStreamEndReason?

    public init(openStreams: Int, startedAfter: SyncStreamEndReason?) {
        self.openStreams = openStreams
        self.startedAfter = startedAfter
    }
}

/// A sync iteration ended and its response, if it had one, was closed.
public struct SyncStreamEnded: Sendable, Equatable {
    public let reason: SyncStreamEndReason

    /// Seconds from the response being established to its being closed, or `nil` when the iteration ended
    /// before it had a response.
    public let lifetime: TimeInterval?

    /// The protocol the response travelled over, or `nil` when it had no response or the transport doesn't report
    /// one. A `URLSession` reports it with the task's metrics, which arrive when the task ends, so this event waits
    /// briefly for them.
    public let networkProtocol: SyncStreamProtocol?

    public init(reason: SyncStreamEndReason, lifetime: TimeInterval?, networkProtocol: SyncStreamProtocol? = nil) {
        self.reason = reason
        self.lifetime = lifetime
        self.networkProtocol = networkProtocol
    }
}

/// A checkpoint request this client sent was applied locally.
public struct SyncCheckpointApplied: Sendable, Equatable {
    /// Seconds from the client first sending the request to the core applying a checkpoint that includes it.
    public let latency: TimeInterval

    public init(latency: TimeInterval) {
        self.latency = latency
    }
}

/// Receives closed, payload-free events about the sync connection. Callbacks run on the sync client's
/// tasks and must return quickly and never throw.
public protocol SyncDiagnosticsObserver: Sendable {
    func syncStreamStarted(_ event: SyncStreamStarted)
    func syncStreamEnded(_ event: SyncStreamEnded)
    func syncCheckpointApplied(_ event: SyncCheckpointApplied)

    /// The connection's sync client has stopped for good: it was disconnected, or its connection was replaced.
    func syncClientStopped()
}

public extension SyncDiagnosticsObserver {
    func syncStreamStarted(_ event: SyncStreamStarted) {}
    func syncStreamEnded(_ event: SyncStreamEnded) {}
    func syncCheckpointApplied(_ event: SyncCheckpointApplied) {}
    func syncClientStopped() {}
}
