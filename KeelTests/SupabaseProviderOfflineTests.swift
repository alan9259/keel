import XCTest
@testable import Keel

/// The Supabase providers against a server this test answers for (plan P3c, its re-review): the
/// real SDK, with every request answered by `StubServer`, so what's checked is how each answer
/// reaches the engine. Above all, only a definitive answer may read as signed out: a token that
/// can't be renewed right now is offline (the re-review found it read as signed out, and a lost
/// deletion reply then counted as done).
@MainActor
final class SupabaseProviderOfflineTests: XCTestCase {
    private let account = UUID(uuidString: "6F1C2B9E-0A4D-4C55-9B1E-2D6F7A8B9C00")!
    private var storage = MemoryAuthStorage()

    override func setUp() {
        super.setUp()
        storage = MemoryAuthStorage()
        StubServer.reset()
    }

    /// A backend over the stub, with a session stored (expired or not) or none.
    private func backend(session: Bool = true, expired: Bool = false) throws -> SupabaseBackend {
        if session { try SupabaseBackend.storeTestSession(in: storage, account: account, expired: expired) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubServer.self]
        return SupabaseBackend(url: URL(string: "https://stub.example.com")!, key: "sb_publishable_stub",
                               storage: storage, session: URLSession(configuration: config))
    }

    private func failure(_ work: () async throws -> Void) async -> Error? {
        do { try await work() } catch { return error }
        return nil
    }

    /// As Auth answers today: with `X-Supabase-Api-Version` (the stub adds it to Auth's replies) and
    /// the error in `code`.
    private static let refreshRefused = #"{"code":"refresh_token_not_found","msg":"Invalid Refresh Token: Refresh Token Not Found"}"#

    // MARK: Her session

    /// The re-review's case: an expired token, the refresh failing for now (the server struggling),
    /// and the request going out with the old token and turned down. Offline: nothing is settled.
    func testATokenThatCantBeRenewedRightNowIsOffline() async throws {
        StubServer.answer = { request in request.url!.path.hasSuffix("/token") ? (503, "{}") : (401, #"{"msg":"JWT expired"}"#) }
        let provider = SupabaseSyncProvider(backend: try backend(expired: true), account: account.uuidString)
        let counting = await failure { _ = try await provider.counts() }
        XCTAssertEqual(counting as? SyncError, .offline)
        let deleting = await failure { try await provider.deleteAccount(ticket: DeletionTicket.make()) }
        XCTAssertEqual(deleting as? SyncError, .offline)
        XCTAssertFalse(StubServer.paths.contains("/functions/v1/delete-account"), "nothing was sent with a stale token")
    }

    /// A gateway's page instead of Auth's answer while renewing is no answer: offline.
    func testAGatewayPageWhileRenewingIsOffline() async throws {
        StubServer.answer = { request in request.url!.path.hasSuffix("/token") ? (403, "<html>blocked</html>") : (200, "[]") }
        let backend = try backend(expired: true)
        let counting = await failure { _ = try await SupabaseSyncProvider(backend: backend, account: account.uuidString).counts() }
        XCTAssertEqual(counting as? SyncError, .offline)
    }

    /// A gateway's JSON with no Auth code while renewing isn't Auth's answer either (fifth review).
    func testAGatewaysJSONWhileRenewingIsOffline() async throws {
        StubServer.answer = { request in request.url!.path.hasSuffix("/token") ? (403, #"{"message":"Forbidden"}"#) : (200, "[]") }
        let backend = try backend(expired: true)
        let counting = await failure { _ = try await SupabaseSyncProvider(backend: backend, account: account.uuidString).counts() }
        XCTAssertEqual(counting as? SyncError, .offline)
        XCTAssertNotNil(backend.accountID, "the session is kept")
    }

    func testNoConnectionWhileRenewingIsOffline() async throws {
        StubServer.answer = { _ in (0, "") }
        let provider = SupabaseSyncProvider(backend: try backend(expired: true), account: account.uuidString)
        let counting = await failure { _ = try await provider.counts() }
        XCTAssertEqual(counting as? SyncError, .offline)
    }

    /// The server refusing the refresh is definitive: signed out, and the SDK forgets the session.
    func testARefreshTheServerRefusesIsSignedOut() async throws {
        StubServer.answer = { request in request.url!.path.hasSuffix("/token") ? (400, Self.refreshRefused) : (200, "[]") }
        let backend = try backend(expired: true)
        let provider = SupabaseSyncProvider(backend: backend, account: account.uuidString)
        let counting = await failure { _ = try await provider.counts() }
        XCTAssertEqual(counting as? SyncError, .signedOut)
        XCTAssertNil(backend.accountID)
    }

    func testNoSessionIsSignedOut() async throws {
        let provider = SupabaseSyncProvider(backend: try backend(session: false))
        let counting = await failure { _ = try await provider.counts() }
        XCTAssertEqual(counting as? SyncError, .signedOut)
        XCTAssertTrue(StubServer.paths.isEmpty, "nothing sent")
    }

    /// A session for another account than the engine's is refused before anything is sent.
    func testASessionForAnotherAccountIsRefused() async throws {
        let provider = SupabaseSyncProvider(backend: try backend(), account: "0b0b0b0b-0000-4000-8000-000000000001")
        let pulling = await failure { _ = try await provider.pull("check_ins", after: 0, limit: 10) }
        XCTAssertEqual(pulling as? SyncError, .signedOut)
        XCTAssertTrue(StubServer.paths.isEmpty)
    }

    /// A token turned down after the session was checked expired on the way: try again.
    func testATokenTurnedDownAfterTheCheckIsOffline() async throws {
        StubServer.answer = { _ in (401, #"{"code":"PGRST303","message":"JWT expired"}"#) }
        let provider = SupabaseSyncProvider(backend: try backend(), account: account.uuidString)
        let counting = await failure { _ = try await provider.counts() }
        XCTAssertEqual(counting as? SyncError, .offline)
        let deleting = await failure { try await provider.deleteAccount(ticket: DeletionTicket.make()) }
        XCTAssertEqual(deleting as? SyncError, .offline)
    }

    func testAServerErrorOrARateLimitIsOffline() async throws {
        for status in [408, 429, 500, 503] {
            StubServer.answer = { _ in (status, "{}") }
            let provider = SupabaseSyncProvider(backend: try backend(), account: account.uuidString)
            let pushing = await failure { _ = try await provider.counts() }
            XCTAssertEqual(pushing as? SyncError, .offline, "\(status)")
        }
    }

    // MARK: Deleting her account

    /// `delete-account` answering that it deleted nothing is the server's answer: refused, and the
    /// session stays (she's still signed in).
    func testTheServerSayingNothingWasDeletedIsRefused() async throws {
        StubServer.answer = { _ in (409, #"{"error":"not_deleted"}"#) }
        let backend = try backend()
        let deleting = await failure { try await SupabaseSyncProvider(backend: backend, account: account.uuidString).deleteAccount(ticket: DeletionTicket.make()) }
        XCTAssertEqual(deleting as? SyncError, .refused("not_deleted"))
        XCTAssertNotNil(backend.accountID)
    }

    func testDeletedSignsOutHere() async throws {
        StubServer.answer = { request in (200, request.url!.path.hasSuffix("/logout") ? "" : #"{"deleted":true}"#) }
        let backend = try backend()
        try await SupabaseSyncProvider(backend: backend, account: account.uuidString).deleteAccount(ticket: DeletionTicket.make())
        XCTAssertNil(backend.accountID)
        XCTAssertTrue(StubServer.paths.contains("/functions/v1/delete-account"))
    }

    /// The ticket's answer, with no session needed: gone signs out here; the rest are read as said.
    func testTheTicketsAnswerIsRead() async throws {
        let backend = try backend()
        let provider = SupabaseSyncProvider(backend: backend, account: account.uuidString)
        StubServer.answer = { _ in (200, #"{"status":"not_deleted"}"#) }
        let notDeleted = try await provider.deletionStatus(ticket: DeletionTicket.make())
        XCTAssertEqual(notDeleted, .notDeleted)
        StubServer.answer = { _ in (200, #"{"status":"unknown"}"#) }
        let unknown = try await provider.deletionStatus(ticket: DeletionTicket.make())
        XCTAssertEqual(unknown, .unknown)
        XCTAssertNotNil(backend.accountID)
        StubServer.answer = { _ in (503, "{}") }
        let unavailable = await failure { _ = try await provider.deletionStatus(ticket: DeletionTicket.make()) }
        XCTAssertEqual(unavailable as? SyncError, .offline)
        StubServer.answer = { request in (200, request.url!.path.hasSuffix("/logout") ? "" : #"{"status":"deleted"}"#) }
        let deleted = try await provider.deletionStatus(ticket: DeletionTicket.make())
        XCTAssertEqual(deleted, .deleted)
        XCTAssertNil(backend.accountID, "the session kept here was for an account that's gone")
    }

    func testATicketIsFortyThreeRandomCharacters() {
        let a = DeletionTicket.make(), b = DeletionTicket.make()
        XCTAssertEqual(a.count, 43)
        XCTAssertNotNil(a.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression))
        XCTAssertNotEqual(a, b)
    }

    // MARK: Ids

    /// A thousand ids go in requests of a hundred: one URL with them all is refused by gateways.
    func testAThousandIdsGoInRequestsOfAHundred() async throws {
        StubServer.answer = { _ in (200, "[]") }
        let provider = SupabaseSyncProvider(backend: try backend(), account: account.uuidString)
        let ids = (0..<1000).map { _ in UUID() }
        _ = try await provider.fetch("check_ins", ids: ids)
        try await provider.deleteHealth("health_samples", ids: ids)
        let rest = StubServer.urls.filter { $0.path.hasPrefix("/rest/v1/") }
        XCTAssertEqual(rest.count, 20)
        for url in rest {
            let query = url.query?.removingPercentEncoding ?? ""
            let sent = query.components(separatedBy: ",").filter { $0.count >= 36 }.count
            XCTAssertLessThanOrEqual(sent, 100)
        }
    }

    // MARK: Her account

    func testSigningInHearsWhyNot() async throws {
        let accounts = SupabaseAccountProvider(backend: try backend(session: false))
        StubServer.answer = { _ in (429, #"{"code":"over_request_rate_limit","msg":"Too many requests"}"#) }
        let limited = await failure { _ = try await accounts.signIn(email: "her@example.com", password: "pw") }
        XCTAssertEqual(limited as? SyncError, .offline, "too many tries: try again later")
        StubServer.answer = { _ in (400, #"{"code":"invalid_credentials","msg":"Invalid login credentials"}"#) }
        let wrong = await failure { _ = try await accounts.signIn(email: "her@example.com", password: "pw") }
        guard case SyncError.refused = try XCTUnwrap(wrong) else { return XCTFail("\(String(describing: wrong))") }
        StubServer.answer = { _ in (422, #"{"code":"weak_password","msg":"Password should be at least 6 characters.","weak_password":{"reasons":["length"]}}"#) }
        let weak = await failure { _ = try await accounts.signUp(email: "her@example.com", password: "pw") }
        XCTAssertEqual(weak as? SyncError, .weakPassword)
    }

    func testSigningOutWithNoConnectionClearsTheSession() async throws {
        StubServer.answer = { _ in (0, "") }
        let backend = try backend()
        XCTAssertNotNil(backend.accountID)
        await SupabaseAccountProvider(backend: backend).signOut()
        XCTAssertNil(backend.accountID)
    }

    // MARK: The mapping, for answers the SDK passes through

    func testTheMappingOfOtherErrors() {
        XCTAssertEqual(syncError(URLError(.timedOut)) as? SyncError, .offline)
        XCTAssertEqual(sessionError(URLError(.notConnectedToInternet)) as? SyncError, .offline)
        XCTAssertTrue(syncError(CancellationError()) is CancellationError)
    }
}

/// Answers every request the SDK makes in these tests. Status 0 is no connection.
final class StubServer: URLProtocol {
    nonisolated(unsafe) static var answer: (URLRequest) -> (Int, String) = { _ in (500, "{}") }
    nonisolated(unsafe) private static var seen: [URL] = []
    private static let lock = NSLock()

    static func reset() {
        lock.withLock {
            answer = { _ in (500, "{}") }
            seen = []
        }
    }

    static var urls: [URL] { lock.withLock { seen } }
    static var paths: [String] { urls.map(\.path) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.lock.withLock { () -> (Int, String) in
            Self.seen.append(request.url!)
            return Self.answer(request)
        }
        guard status != 0 else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var headers = ["Content-Type": "application/json"]
        // Auth says which error format it uses; with this, the SDK reads the error from `code`.
        if request.url!.path.hasPrefix("/auth/v1/") { headers["X-Supabase-Api-Version"] = "2024-01-01" }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
