import Foundation
@testable import PowerSync
import Testing

struct CachingCredentialsConnectorTests {
    /// A JWT with the given payload; the header and the signature are not read.
    private static func jwt(_ claims: [String: Any]) throws -> String {
        func encode(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = encode(Data(#"{"alg":"RS256"}"#.utf8))
        let payload = encode(try JSONSerialization.data(withJSONObject: claims))
        return "\(header).\(payload).c2lnbmF0dXJl"
    }

    private final class Inner: PowerSyncBackendConnectorProtocol, Sendable {
        private let tokens: Mutex<[String]>
        private let fetches = Mutex(0)

        init(tokens: [String]) {
            self.tokens = Mutex(tokens)
        }

        var fetchCount: Int { fetches.withLock { $0 } }

        func fetchCredentials() async throws -> PowerSyncCredentials? {
            fetches.withLock { $0 += 1 }
            let token = tokens.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
            return PowerSyncCredentials(endpoint: "https://sync.test", token: token)
        }

        func uploadData(database: any PowerSyncDatabaseProtocol) async throws {}
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func handsOutCachedCredentialsWhileTheTokenHasMoreThanTheMarginLeft() async throws {
        let inner = Inner(tokens: [try Self.jwt(["exp": start.timeIntervalSince1970 + 300])])
        let clock = Mutex(start)
        let connector = CachingCredentialsConnector(inner: inner, now: { clock.withLock { $0 } })

        _ = try await connector.fetchCredentials()
        clock.withLock { $0 = start.addingTimeInterval(239) }
        _ = try await connector.fetchCredentials()

        #expect(inner.fetchCount == 1)
    }

    @Test func fetchesAgainOnceTheTokenHasLessThanTheMarginLeft() async throws {
        let first = try Self.jwt(["exp": start.timeIntervalSince1970 + 300])
        let second = try Self.jwt(["exp": start.timeIntervalSince1970 + 600])
        let inner = Inner(tokens: [first, second])
        let clock = Mutex(start)
        let connector = CachingCredentialsConnector(inner: inner, now: { clock.withLock { $0 } })

        #expect(try await connector.fetchCredentials()?.token == first)
        // 59 seconds left: the service would accept it and then close the stream at once.
        clock.withLock { $0 = start.addingTimeInterval(241) }
        #expect(try await connector.fetchCredentials()?.token == second)
        #expect(inner.fetchCount == 2)
    }

    /// A reconnect after a freeze or a cut across the expiry: the token expired long ago.
    @Test func fetchesAgainWhenTheTokenHasExpired() async throws {
        let first = try Self.jwt(["exp": start.timeIntervalSince1970 + 300])
        let second = try Self.jwt(["exp": start.timeIntervalSince1970 + 3000])
        let inner = Inner(tokens: [first, second])
        let clock = Mutex(start)
        let connector = CachingCredentialsConnector(inner: inner, now: { clock.withLock { $0 } })

        _ = try await connector.fetchCredentials()
        clock.withLock { $0 = start.addingTimeInterval(1_800) }

        #expect(try await connector.fetchCredentials()?.token == second)
    }

    @Test func fetchesWhenCachingIsNotAllowedAndAfterInvalidation() async throws {
        let inner = Inner(tokens: [try Self.jwt(["exp": start.timeIntervalSince1970 + 300])])
        let connector = CachingCredentialsConnector(inner: inner, now: { start })

        _ = try await connector.fetchCredentials()
        _ = try await connector.fetchCredentials(allowCached: false)
        #expect(inner.fetchCount == 2)
        await connector.invalidateCachedCredentials()
        _ = try await connector.fetchCredentials()
        #expect(inner.fetchCount == 3)
    }

    /// A token that is not a JWT with a numeric `exp` is kept as before: the service's answer decides.
    @Test(arguments: ["not-a-jwt", "a.b", "a.!!!.c", "e30.e30.c"])
    func keepsCredentialsWhoseTokenHasNoReadableExpiry(token: String) async throws {
        let inner = Inner(tokens: [token])
        let clock = Mutex(start)
        let connector = CachingCredentialsConnector(inner: inner, now: { clock.withLock { $0 } })

        _ = try await connector.fetchCredentials()
        clock.withLock { $0 = start.addingTimeInterval(86_400) }
        _ = try await connector.fetchCredentials()

        #expect(inner.fetchCount == 1)
    }

    @Test func readsTheExpiryOfATokenWhosePayloadNeedsPaddingAndUrlSafeCharacters() throws {
        // A payload whose base64 contains "-" and "_" once url-safe encoded, and needs two padding characters.
        let claims: [String: Any] = ["sub": "user??>>", "aud": "x", "exp": 1_800_000_300]
        let credentials = PowerSyncCredentials(endpoint: "https://sync.test", token: try Self.jwt(claims))

        #expect(credentials.tokenExpiry == Date(timeIntervalSince1970: 1_800_000_300))
    }
}
