import Foundation
@testable import PowerSync
import Testing

/// A `/sync/stream` response that stays open until the client ends the request, and counts how many are open.
private final class OpenStreamProtocol: URLProtocol {
    static let open = PowerSync.Mutex(0)

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix("stream.test") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.open.withLock { $0 += 1 }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"token_expires_in": 4000}"#.utf8 + [10]))
        // The response never finishes: only the client ending the request stops it.
    }

    override func stopLoading() {
        Self.open.withLock { $0 -= 1 }
    }
}

struct SyncStreamHandleTests {
    @Test func closingTheHandleEndsTheURLSessionRequestWithoutAReader() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OpenStreamProtocol.self]
        let session = URLSession(configuration: configuration)
        var request = URLRequest(url: URL(string: "https://open-stream.test/sync/stream")!)
        request.httpMethod = "POST"

        let handle = SyncStreamHandle()
        let (response, stream) = try await session.client.receiveSyncLines(request: request, logger: nil, handle: handle)
        #expect(response.statusCode == 200)
        try await waitUntil { OpenStreamProtocol.open.withLock { $0 } == 1 }
        #expect(await session.client.runningStreamCount() == 1)

        // The response is held and nobody reads it, so neither task cancellation nor deallocation would end it.
        handle.close()
        try await waitUntil { OpenStreamProtocol.open.withLock { $0 } == 0 }
        #expect(await session.client.runningStreamCount() == 0)
        withExtendedLifetime(stream) {}
        session.invalidateAndCancel()
    }

    @Test func aHandleClosedBeforeItsRequestExistsCancelsTheRequestOnceAttached() {
        let handle = SyncStreamHandle()
        let cancelled = PowerSync.Mutex(0)

        handle.close()
        handle.close()
        handle.attach { cancelled.withLock { $0 += 1 } }

        #expect(cancelled.withLock { $0 } == 1)
        #expect(handle.isClosed)
    }

    @Test func theLedgerClosesWhatIsStillOpen() {
        let ledger = SyncStreamLedger()
        let cancelled = PowerSync.Mutex(0)
        let handles = (0..<3).map { _ in SyncStreamHandle() }
        for handle in handles {
            handle.attach { cancelled.withLock { $0 += 1 } }
        }

        #expect(ledger.register(handles[0]) == 1)
        #expect(ledger.register(handles[1]) == 2)
        handles[0].close()
        #expect(ledger.openCount == 1)

        #expect(ledger.closeAll() == 1)
        #expect(ledger.openCount == 0)
        #expect(cancelled.withLock { $0 } == 2)
        // A response that was never established is not counted, and closing it again does nothing.
        handles[2].close()
        handles[2].close()
        #expect(cancelled.withLock { $0 } == 3)
    }

    private struct StreamConnector: PowerSyncBackendConnectorProtocol {
        func fetchCredentials() async throws -> PowerSyncCredentials? {
            PowerSyncCredentials(endpoint: "https://ghost.stream.test", token: "token")
        }

        func uploadData(database: any PowerSyncDatabaseProtocol) async throws {}
    }

    private final class StartedStreams: SyncDiagnosticsObserver {
        private let state = PowerSync.Mutex<[SyncStreamStarted]>([])
        var started: [SyncStreamStarted] { state.withLock { $0 } }
        func syncStreamStarted(_ event: SyncStreamStarted) { state.withLock { $0.append(event) } }
    }

    private func connectOnce(session: URLSession) async throws -> [SyncStreamStarted] {
        let observer = StartedStreams()
        let db = PowerSyncDatabaseImpl(
            identifier: ":memory:",
            activeInstanceStore: DatabaseGroupCollection(),
            logger: DefaultLogger(),
            pool: AsyncConnectionPool(location: .inMemory, logger: DefaultLogger()),
            customHttpClient: session.client,
            schema: Schema(tables: [Table(name: "users", columns: [.text("name")])])
        )
        var options = ConnectOptions()
        options.diagnosticsObserver = observer
        try await db.connect(connector: StreamConnector(), options: options)
        try await waitUntil { observer.started.count == 1 }
        try await db.disconnect()
        try await db.close()
        return observer.started
    }

    @Test func aSingleStreamIsCountedOnce() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OpenStreamProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        #expect(try await connectOnce(session: session).map(\.openStreams) == [1])
    }

    /// A request the session is still serving, one the client did not make or did not end, is counted even though no
    /// handle of the connection is open.
    @Test func aRequestTheSessionIsStillServingRaisesTheOpenStreamCount() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OpenStreamProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://ghost.stream.test/sync/stream")!)
        request.httpMethod = "POST"
        let (ghost, _) = try await session.bytes(for: request)

        #expect(try await connectOnce(session: session).map(\.openStreams) == [2])
        withExtendedLifetime(ghost) {}
    }

    @Test(arguments: [
        ("h3", SyncStreamProtocol.h3), ("h2", .h2), ("http/1.1", .http11), ("H2", .h2),
        ("h3-29", .other), ("spdy/3.1", .other),
    ])
    func mapsALPNNamesToTheClosedList(name: String, expected: SyncStreamProtocol) {
        #expect(SyncStreamProtocol(networkProtocolName: name) == expected)
    }

    @Test func reportsNoProtocolWhenTheTransportNamesNone() {
        #expect(SyncStreamProtocol(networkProtocolName: nil) == nil)
        #expect(SyncStreamProtocol(networkProtocolName: "") == nil)
    }

    /// The task's metrics arrive after the request ended: the handle waits for them, but not for a transport that
    /// never reports, and not beyond the timeout.
    @Test func waitsForMetricsOnlyFromATransportThatReportsThem() async {
        let silent = SyncStreamHandle()
        #expect(await silent.protocolAfterClose(timeout: 5) == nil)

        let late = SyncStreamHandle()
        late.expectProtocolMetrics()
        Task {
            try? await sleepForSeconds(seconds: 0.1)
            late.recordProtocol(.h3)
        }
        #expect(await late.protocolAfterClose(timeout: 5) == .h3)

        let never = SyncStreamHandle()
        never.expectProtocolMetrics()
        #expect(await never.protocolAfterClose(timeout: 0.1) == nil)
    }
}
