import Foundation

/// Her account on the backend (docs/supabase-migration-plan.md §10, P3c): signing in, signing up,
/// a password reset, and signing out. `SyncEngine` only ever sees the account id this gives it;
/// nothing above it knows which backend it is. The Supabase one is in `Sync/Supabase/`.
@MainActor
protocol AccountProvider: AnyObject {
    /// Her account id while she's signed in (lower case, as the server writes `owner_id`).
    var accountID: String? { get }

    /// Signs in with her email and password. Returns her account id.
    func signIn(email: String, password: String) async throws -> String

    /// Makes her account. With "Confirm email" on (D3) she signs in once she has opened the link
    /// the server emails her; until then the result is `.confirmEmail`.
    func signUp(email: String, password: String) async throws -> SignUpResult

    /// Emails her a link to choose a new password.
    func resetPassword(email: String) async throws

    /// Signs out here; her account and its data stay on the server.
    func signOut() async
}

enum SignUpResult: Equatable {
    case signedIn(account: String)
    /// She confirms her address first: the server has emailed her a link.
    case confirmEmail
}
