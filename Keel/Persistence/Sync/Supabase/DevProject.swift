#if DEBUG
import Foundation
import Supabase

/// The dev Supabase project (plan P3c): debug builds only, so no release build carries its address.
/// Internal and release builds get their own project's settings at P5.
enum DevProject {
    static let url = URL(string: "https://fvhivsajpszuoxhatquy.supabase.co")!
    /// Publishable: made to ship in apps; row-level security does the rest.
    static let publishableKey = "sb_publishable_F-zvynoPCzCAAf2yHzu4lQ_dCq-3DsU"
}

/// The dev project's backend for a debug build, made the first time she chooses Back up and sync
/// (never in local-only mode, S17). Its session is kept in a file: the unsigned simulator build has
/// no Keychain. Internal and release builds keep it in the Keychain (P5).
@MainActor
final class DevBackend {
    private(set) lazy var backend = SupabaseBackend(url: DevProject.url, key: DevProject.publishableKey,
                                                    storage: FileAuthStorage(name: "keel-dev-session"))

    func syncProvider(account: String) -> SyncProvider { SupabaseSyncProvider(backend: backend, account: account) }
    func accountProvider() -> AccountProvider { SupabaseAccountProvider(backend: backend) }
}

/// A session kept in Application Support, protected while the phone is locked (debug builds).
final class FileAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let folder: URL
    private let lock = NSLock()

    init(name: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = base.appendingPathComponent(name, isDirectory: true)
    }

    private func file(_ key: String) -> URL {
        folder.appendingPathComponent(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "session")
    }

    func store(key: String, value: Data) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Readable once the phone has been unlocked since starting, as the Keychain item a release
            // build uses is: a sync started while it's locked still has her session.
            try value.write(to: file(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func retrieve(key: String) throws -> Data? {
        lock.withLock { try? Data(contentsOf: file(key)) }
    }

    func remove(key: String) throws {
        lock.withLock { try? FileManager.default.removeItem(at: file(key)) }
    }
}
#endif
