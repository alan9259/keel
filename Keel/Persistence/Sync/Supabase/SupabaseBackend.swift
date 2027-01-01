import Foundation
import Supabase

// Supabase, and only here (docs/supabase-migration-plan.md §10, P3c; `SupabaseImportGuardTests`):
// the project's client, the sync provider and the account provider over it. Everything above sees
// `SyncProvider` and `AccountProvider` only, so an SDK upgrade stays in this folder.

/// One Supabase project: its client, signed in as her (or not yet).
@MainActor
final class SupabaseBackend {
    let client: SupabaseClient

    /// `storage` keeps her session: the Keychain in the app, memory in tests (two phones in one
    /// process each need their own). `session` is for tests that answer for the server.
    init(url: URL, key: String, storage: any AuthLocalStorage = KeychainLocalStorage(service: "com.therecalibrationyears.keel.supabase"),
         storageKey: String = "keel.session", session: URLSession = .shared) {
        client = SupabaseClient(
            supabaseURL: url, supabaseKey: key,
            options: SupabaseClientOptions(auth: .init(storage: storage, storageKey: storageKey,
                                                       emitLocalSessionAsInitialSession: true),
                                           global: .init(session: session)))
    }

    /// Her account id while a session is stored (lower case, as the server writes `owner_id`).
    var accountID: String? { client.auth.currentUser?.id.uuidString.lowercased() }

    /// Her session, renewed first if it has expired. The SDK sends a request with whatever token
    /// it has when it can't renew one, and a 401 then says nothing about why; asked here, the
    /// answer is definitive or it's offline (P3c review).
    func validSession() async throws -> Session {
        do { return try await client.auth.session } catch { throw sessionError(error) }
    }

    #if DEBUG
    /// Stores a session as if she had signed in, before a backend over `storage` is made (tests
    /// that answer for the server). `expired`: the SDK must renew it before using it.
    static func storeTestSession(in storage: any AuthLocalStorage, key: String = "keel.session", account: UUID, expired: Bool) throws {
        let now = Date()
        let user = User(id: account, appMetadata: [:], userMetadata: [:], aud: "authenticated", createdAt: now, updatedAt: now)
        let expiresAt = expired ? now.addingTimeInterval(-60) : now.addingTimeInterval(3600)
        let session = Session(accessToken: "test-access-token", tokenType: "bearer", expiresIn: 3600,
                              expiresAt: expiresAt.timeIntervalSince1970, refreshToken: "test-refresh-token", user: user)
        try storage.store(key: key, value: JSONEncoder().encode(session))
    }

    /// Her session's access token (tests: a retry after a lost reply sends the same one).
    func accessToken() async throws -> String { try await client.auth.session.accessToken }

    /// `delete-account` with a given token (tests). Only while no session is stored: the SDK puts a
    /// stored session's token in place of this one.
    func deleteAccount(accessToken: String) async throws {
        do {
            try await client.functions.invoke("delete-account", options: FunctionInvokeOptions(
                method: .post, headers: ["Authorization": "Bearer \(accessToken)"]))
        } catch { throw syncError(error) }
    }
    #endif
}

/// A session kept in memory only (tests).
final class MemoryAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()

    init() {}

    func store(key: String, value: Data) throws { lock.withLock { values[key] = value } }
    func retrieve(key: String) throws -> Data? { lock.withLock { values[key] } }
    func remove(key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
}

/// Why her session couldn't be had: `signedOut` only when there's none or the server said it's
/// gone (it refused the refresh); no connection, a server error, a rate limit or a timeout is
/// `offline`, since the session may be fine (P3c review).
func sessionError(_ error: Error) -> Error {
    if error is SyncError || error is CancellationError { return error }
    if error is URLError { return SyncError.offline }
    guard let auth = error as? AuthError else { return SyncError.offline }
    switch auth {
    case .sessionMissing:
        return SyncError.signedOut
    case .api(_, let code, _, let response):
        // Auth's own refusal is an answer (it names an error); a reply it didn't write isn't: a
        // gateway's page the SDK can't read, or a gateway's JSON with no Auth code. Nor is a server
        // error or a rate limit (P3c, third and fifth reviews).
        if syncError(status: response.statusCode) == .offline || code == .unexpectedFailure || code == .unknown {
            return SyncError.offline
        }
        return SyncError.signedOut
    case .refreshDiscarded:
        return SyncError.offline   // signed out or replaced while renewing: ask again
    default:
        return SyncError.signedOut
    }
}

/// What a failed request means to the engine: no answer worth having yet (try again later), her
/// session gone, or a refusal. A server error, a rate limit or a timeout is the first: the server
/// didn't answer the question. So is a 401: her session is checked before every request
/// ([SupabaseBackend.validSession]), so a token turned down after that is one that expired on the
/// way, not one the server ended (P3c review).
func syncError(_ error: Error) -> Error {
    if error is SyncError || error is CancellationError { return error }
    if error is URLError { return SyncError.offline }
    if error is AuthError { return sessionError(error) }
    if let functions = error as? FunctionsError {
        switch functions {
        case .relayError: return SyncError.offline
        case .httpError(let code, _): return syncError(status: code) ?? SyncError.refused("function: \(code)")
        }
    }
    if let http = error as? HTTPError {
        return syncError(status: http.response.statusCode) ?? SyncError.refused("http: \(http.response.statusCode)")
    }
    if let postgrest = error as? PostgrestError {
        // PGRST301-303: her token expired on the way, as a 401 does.
        if postgrest.code?.hasPrefix("PGRST30") == true { return SyncError.offline }
        return SyncError.refused("\(postgrest.code ?? "postgrest"): \(postgrest.message)")
    }
    return SyncError.refused(String(describing: error))
}

private func syncError(status: Int) -> SyncError? {
    switch status {
    case 401, 408, 429, 500...599: .offline
    default: nil
    }
}

@discardableResult
private func asSync<T>(_ work: () async throws -> T) async throws -> T {
    do { return try await work() } catch { throw syncError(error) }
}

/// Ids per request: each is about 39 characters of the query string, and a URL past a few
/// thousand characters is refused (supabase-kt stops at 8,000; gateways vary).
let idsPerRequest = 100

/// `SyncProvider` over the Data API (plan §10, P2's contract): rows go through `SyncWire` both
/// ways, exactly as `FakeSyncProvider` sends them, and the server's write trigger and row-level
/// security decide what's kept. It acts as the signed-in account and fails if there's none.
@MainActor
final class SupabaseSyncProvider: SyncProvider {
    private let backend: SupabaseBackend
    /// The account the engine signed in as; a session for any other is refused (P3c review).
    private let expected: String?
    private var client: SupabaseClient { backend.client }

    init(backend: SupabaseBackend, account: String? = nil) {
        self.backend = backend
        self.expected = account?.lowercased()
    }

    /// Her account, from a session checked (and renewed if need be) just now.
    private func account() async throws -> String {
        let account = try await backend.validSession().user.id.uuidString.lowercased()
        guard expected == nil || account == expected else { throw SyncError.signedOut }
        return account
    }

    private struct AppConfig: Decodable {
        let sync_enabled: Bool
        let min_app_version: String
    }

    func config() async throws -> SyncConfig {
        try await asSync {
            let row: AppConfig = try await client.from("app_config").select("sync_enabled,min_app_version")
                .single().execute().value
            return SyncConfig(syncEnabled: row.sync_enabled, minAppVersion: row.min_app_version)
        }
    }

    func push(_ table: String, _ records: [RemoteRecord]) async throws -> [RemoteRecord] {
        guard !records.isEmpty else { return [] }
        _ = try await account()
        return try await asSync {
            let rows = try records.map(SyncWire.row(for:))
            // merge-duplicates on (owner_id, id), returning what the server kept: a row it dropped
            // for a newer copy isn't returned (P2).
            let stored: [SyncRow] = try await client.from(table)
                .upsert(rows, onConflict: "owner_id,id", returning: .representation)
                .execute().value
            return try stored.map { try SyncWire.record(from: $0, table: table) }
        }
    }

    func pull(_ table: String, after cursor: Int64, limit: Int) async throws -> [RemoteRecord] {
        _ = try await account()
        return try await asSync {
            let page: [SyncRow] = try await client.from(table).select()
                .gt("server_seq", value: Int(cursor))
                .order("server_seq", ascending: true)
                .limit(limit)
                .execute().value
            return try page.map { try SyncWire.record(from: $0, table: table) }
        }
    }

    func fetch(_ table: String, ids: [UUID]) async throws -> [RemoteRecord] {
        guard !ids.isEmpty else { return [] }
        _ = try await account()
        return try await asSync {
            var records: [RemoteRecord] = []
            for start in stride(from: 0, to: ids.count, by: idsPerRequest) {
                let chunk = ids[start..<min(start + idsPerRequest, ids.count)].map(\.uuidString)
                let rows: [SyncRow] = try await client.from(table).select().in("id", values: chunk).execute().value
                records += try rows.map { try SyncWire.record(from: $0, table: table) }
            }
            return records
        }
    }

    private struct Count: Decodable {
        let table_name: String
        let live: Int
        let tombstones: Int
    }

    func counts() async throws -> [String: SyncCount] {
        _ = try await account()
        return try await asSync {
            let rows: [Count] = try await client.rpc("sync_counts").execute().value
            return Dictionary(uniqueKeysWithValues: rows.map { ($0.table_name, SyncCount(live: $0.live, tombstones: $0.tombstones)) })
        }
    }

    func pushHealth(_ table: String, _ records: [RemoteRecord]) async throws {
        guard !records.isEmpty else { return }
        _ = try await account()
        try await asSync {
            try await client.from(table)
                .upsert(try records.map(SyncWire.row(for:)), onConflict: "owner_id,id", returning: .minimal)
                .execute()
        }
    }

    func deleteHealth(_ table: String, ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        _ = try await account()
        try await asSync {
            for start in stride(from: 0, to: ids.count, by: idsPerRequest) {
                let chunk = ids[start..<min(start + idsPerRequest, ids.count)].map(\.uuidString)
                try await client.from(table).delete(returning: .minimal).in("id", values: chunk).execute()
            }
        }
    }

    func deleteAllHealth() async throws {
        let account = try await account()
        try await asSync {
            for table in SyncTables.health {
                try await client.from(table.name).delete(returning: .minimal).eq("owner_id", value: account).execute()
            }
        }
    }

    func deleteAccount(ticket: String) async throws {
        _ = try await account()
        do {
            try await client.functions.invoke("delete-account", options: FunctionInvokeOptions(method: .post, body: ["ticket": ticket]))
        } catch FunctionsError.httpError(409, _) {
            throw SyncError.refused("not_deleted")   // the server answered: nothing was deleted
        } catch {
            throw syncError(error)
        }
        try? await client.auth.signOut(scope: .local)
    }

    private struct Status: Decodable { let status: DeletionStatus }

    func deletionStatus(ticket: String) async throws -> DeletionStatus {
        let status: DeletionStatus = try await asSync {
            let answer: Status = try await client.functions.invoke(
                "deletion-status", options: FunctionInvokeOptions(method: .post, body: ["ticket": ticket]))
            return answer.status
        }
        // Gone: the session kept here is for an account that no longer exists.
        if status == .deleted { try? await client.auth.signOut(scope: .local) }
        return status
    }
}

/// `AccountProvider` over Supabase Auth (email and password; Apple and Google come with their
/// keys, plan P0/P3c).
@MainActor
final class SupabaseAccountProvider: AccountProvider {
    private let backend: SupabaseBackend

    init(backend: SupabaseBackend) {
        self.backend = backend
    }

    var accountID: String? { backend.accountID }

    func signIn(email: String, password: String) async throws -> String {
        // Any session left from before (a reinstall keeps the Keychain) goes first.
        try? await backend.client.auth.signOut(scope: .local)
        return try await accountError {
            try await backend.client.auth.signIn(email: email, password: password).user.id.uuidString.lowercased()
        }
    }

    func signUp(email: String, password: String) async throws -> SignUpResult {
        try? await backend.client.auth.signOut(scope: .local)
        return try await accountError {
            switch try await backend.client.auth.signUp(email: email, password: password) {
            case .session(let session): return .signedIn(account: session.user.id.uuidString.lowercased())
            case .user: return .confirmEmail
            }
        }
    }

    func resetPassword(email: String) async throws {
        try await accountError { try await backend.client.auth.resetPasswordForEmail(email) }
    }

    /// Signing in, a refusal is the server's answer (wrong password, unconfirmed address), not a
    /// lost session. No connection, a server error or a rate limit is offline: trying again may
    /// work (P3c review). A weak password is its own answer.
    @discardableResult
    private func accountError<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch {
            if error is URLError { throw SyncError.offline }
            if error is CancellationError { throw error }
            if case AuthError.weakPassword = error { throw SyncError.weakPassword }
            if case AuthError.api(_, _, _, let response) = error, syncError(status: response.statusCode) == .offline,
               response.statusCode != 401 {
                throw SyncError.offline
            }
            throw SyncError.refused(String(describing: error))
        }
    }

    func signOut() async {
        try? await backend.client.auth.signOut(scope: .local)
    }
}
