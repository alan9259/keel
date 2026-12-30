import Foundation

/// Where this phone is with sync (docs/supabase-migration-plan.md §10, §11). Kept in
/// `DeviceState.syncModeRaw`.
///
///     localOnly ─choose─▶ connecting ─signed in─▶ uploading ─counts match─▶ syncing
///                              │                     ▲   │                    │  ▲
///                              └──cancel──▶ localOnly │   └──kill switch──▶ paused
///                                                     └────── kill switch off ─┘
///
/// Stop syncing, sign out and delete account go back to local-only from any mode.
enum SyncMode: String, Equatable, CaseIterable {
    /// Everything stays on this phone; nothing is built that could reach a server (S17).
    case localOnly
    /// She chose to back up and sync and is signing in (or confirming her email, D3).
    case connecting
    /// Signed in: her rows are on their way up, and the server's counts haven't matched yet.
    case uploading
    /// Backed up: the counts matched once, and changes go both ways.
    case syncing
    /// The kill switch is on, or this version is below the minimum: nothing is sent, nothing
    /// deleted, the queue kept (S11).
    case paused

    enum Event: Equatable {
        case chooseToSync
        case cancel
        case signedIn
        case countsMatched
        case killSwitchOn
        case killSwitchOff
        /// Stop syncing, sign out or delete account.
        case leave
    }

    /// The mode after `event`, or nil when it doesn't apply in this mode.
    func after(_ event: Event) -> SyncMode? {
        switch (self, event) {
        case (.localOnly, .chooseToSync): .connecting
        case (.connecting, .cancel): .localOnly
        case (.connecting, .signedIn): .uploading
        case (.uploading, .countsMatched): .syncing
        case (.uploading, .killSwitchOn), (.syncing, .killSwitchOn): .paused
        // Back to uploading, which checks the counts again before saying she's backed up.
        case (.paused, .killSwitchOff): .uploading
        case (.connecting, .leave), (.uploading, .leave), (.syncing, .leave), (.paused, .leave): .localOnly
        default: nil
        }
    }

    /// Signed in to an account: the engine runs.
    var isSignedIn: Bool { self == .uploading || self == .syncing || self == .paused }

    /// What Settings offers for her data in this mode (D10, D12, D14, S21).
    var dataOptions: Set<DataOption> {
        isSignedIn ? [.deleteAccount, .stopSyncing, .signOut] : [.deleteAllMyData]
    }

    enum DataOption: Equatable {
        /// Local-only: clear this phone (as today).
        case deleteAllMyData
        /// Delete the account, the server copy and this phone's data (D14).
        case deleteAccount
        /// Delete the account and the server copy, keep this phone's data (D10).
        case stopSyncing
        /// Keep the account, remove her data from this phone (D5).
        case signOut
    }
}

/// How far each table's pull got: the last `server_seq` this phone applied, by table. Saved in
/// `DeviceState.syncCursorsJSON` with the rows they describe, so they reset with the data.
struct SyncCursors: Equatable, Codable {
    var byTable: [String: Int64] = [:]

    subscript(table: String) -> Int64 {
        get { byTable[table] ?? 0 }
        set { byTable[table] = newValue }
    }

    init() {}

    init(json: String?) {
        guard let data = json?.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: Int64].self, from: data) else { return }
        byTable = decoded
    }

    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(byTable)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
