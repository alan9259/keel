import Foundation
import SwiftData

/// This phone's own state, kept apart from her profile (plan R5, P1d): whether she has finished
/// onboarding here, and whether she connected Apple Health here. Both belong to the phone, so a
/// new phone signed in to her account still onboards and asks about Apple Health, even once her
/// profile syncs. It also holds this phone's sync mode, account and cursors (plan §10, P3a), so
/// they go with the data they describe.
///
/// Local only: not `Syncable`, no owner, never in a backup's records or sync. It lives in the main
/// store so it goes with her data: deleting the app or "Delete all my data" removes it, and the
/// next launch onboards afresh. A restore leaves it as it is. There's one per store
/// (`UserRepository.deviceState`).
@Model
final class DeviceState {
    /// When she finished onboarding on this phone.
    var onboardingCompletedAt: Date? = nil
    /// She connected Apple Health on this phone (the app's record of the Connect tap; HealthKit
    /// never reveals read grants).
    var healthKitAuthorized: Bool = false

    /// This phone's sync mode (`SyncMode`). Local-only until she chooses to back up and sync.
    var syncModeRaw: String = "localOnly"
    /// Her account once she has signed in to back up and sync: the owner her rows carry on the
    /// server. Nil in local-only mode.
    var accountID: String? = nil
    /// How far each table's pull got: table name to the last `server_seq` this phone applied, as
    /// JSON (`SyncCursors`).
    var syncCursorsJSON: String? = nil
    /// When a sync last finished.
    var lastSyncedAt: Date? = nil
    /// She chose to back up her Apple Health imports from this phone (plan §6, D2). Off until she
    /// does, and only used while she syncs.
    var healthUploadOn: Bool = false
    /// Health rows removed on this phone that the server still has, by table, as JSON
    /// (`HealthUploadQueue`). Sent as deletes on the next sync; kept only while health upload is on.
    var healthDeletionsJSON: String? = nil
    /// She asked to stop syncing or delete her account, and hasn't heard that it's done (P3c
    /// review): the ticket sent with the request (`DeletionTicket`). Set before the request goes,
    /// cleared once she has left sync or the server has answered that nothing was deleted. While
    /// it's set, passes wait; if the reply was lost, `deletion-status` says from it whether the
    /// account is gone.
    var deletionTicket: String? = nil

    init(onboardingCompletedAt: Date? = nil, healthKitAuthorized: Bool = false) {
        self.onboardingCompletedAt = onboardingCompletedAt
        self.healthKitAuthorized = healthKitAuthorized
    }
}
