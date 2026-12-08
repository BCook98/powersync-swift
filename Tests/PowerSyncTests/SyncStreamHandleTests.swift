import Foundation
@testable import PowerSync
import Testing

/// A `/sync/stream` response that stays open until the client ends the request, and counts how many are open.
private final class OpenStreamProtocol: URLProtocol {
    static let open = PowerSync.Mutex(0)

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "open-stream.test"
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

        // The response is held and nobody reads it, so neither task cancellation nor deallocation would end it.
        handle.close()
        try await waitUntil { OpenStreamProtocol.open.withLock { $0 } == 0 }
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
}
