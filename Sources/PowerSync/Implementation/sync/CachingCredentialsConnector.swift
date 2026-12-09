import Foundation

/// Wraps a ``PowerSyncBackendConnectorProtocol`` to cache and invalidate credentials. 
///
/// Cached credentials are handed out only while their token has at least ``refreshMargin`` seconds left (read from
/// the token's `exp` claim). The core refreshes a token while a stream is being read, but a connection that was cut
/// or frozen across the expiry would otherwise reconnect with an expired token and be refused before the credentials
/// were fetched again.
actor CachingCredentialsConnector {
    /// The service accepts a token for 60 seconds after its `exp` and then closes the stream at once, so a token
    /// with less than this left is as good as expired for opening a stream.
    static let refreshMargin: TimeInterval = 60

    private let inner: PowerSyncBackendConnectorProtocol
    private let now: @Sendable () -> Date
    private var cachedCredentials: PowerSyncCredentials? = nil

    init(inner: PowerSyncBackendConnectorProtocol, now: @escaping @Sendable () -> Date = Date.init) {
        self.inner = inner
        self.now = now
    }
    
    func fetchCredentials(allowCached: Bool = true) async throws -> PowerSyncCredentials? {
        if let credentials = self.cachedCredentials, allowCached, !credentials.expires(within: Self.refreshMargin, of: now()) {
            return credentials
        }
        
        let credentials = try await self.inner.fetchCredentials()
        self.cachedCredentials = credentials
        return credentials
    }
    
    func invalidateCachedCredentials() {
        self.cachedCredentials = nil
    }
    
    nonisolated func uploadData(database: any PowerSyncDatabaseProtocol) async throws {
        // Nonisolated because we don't want this to block fetching credentials.
        try await self.inner.uploadData(database: database)
    }
}

extension PowerSyncCredentials {
    /// The token's `exp` claim, or nil when the token is not a JWT with a numeric `exp`. Only the payload is decoded;
    /// the signature is the service's to check.
    var tokenExpiry: Date? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = claims["exp"] as? NSNumber
        else { return nil }
        return Date(timeIntervalSince1970: exp.doubleValue)
    }

    /// Whether the token expires within `seconds` of `date`, or already has. A token without a readable expiry
    /// is treated as not expiring: the service's refusal and the core's expiry handling still apply to it.
    func expires(within seconds: TimeInterval, of date: Date) -> Bool {
        guard let expiry = tokenExpiry else { return false }
        return expiry.timeIntervalSince(date) < seconds
    }
}
