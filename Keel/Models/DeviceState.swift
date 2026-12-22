import Foundation
import SwiftData

/// This phone's own state, kept apart from her profile (plan R5, P1d): whether she has finished
/// onboarding here, and whether she connected Apple Health here. Both belong to the phone, so a
/// new phone signed in to her account still onboards and asks about Apple Health, even once her
/// profile syncs. Later this holds the sync mode and cursors too (plan §10).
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

    init(onboardingCompletedAt: Date? = nil, healthKitAuthorized: Bool = false) {
        self.onboardingCompletedAt = onboardingCompletedAt
        self.healthKitAuthorized = healthKitAuthorized
    }
}
