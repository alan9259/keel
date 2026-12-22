import XCTest
import SwiftData
@testable import Keel

/// Whether she has onboarded now lives on her profile in the database, not in the
/// Keychain. The Keychain survives deleting the app, so a reinstall used to skip
/// onboarding (and with it the Apple Health and reminders steps). Deleting the app
/// deletes the database, so a reinstall now onboards again.
@MainActor
final class OnboardingStateTests: XCTestCase {

    private let legacyKey = "keel.hasOnboarded"

    private func makeEnv(_ container: ModelContainer) -> AppEnvironment {
        AppEnvironment(container: container, provider: NoopSyncProvider())
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: legacyKey)
        AuthService().signOut()
    }

    /// Regression (reinstall): an empty database means onboarding, even when the old
    /// Keychain/UserDefaults flag from a previous install is still there. (On the
    /// unsigned simulator the Keychain write is a no-op, so the UserDefaults half is
    /// what this exercises; the Keychain half needs a signed device.)
    func testEmptyDatabaseIsNotOnboardedEvenWithTheLegacyFlag() {
        UserDefaults.standard.set(true, forKey: legacyKey)
        Keychain.set("1", for: legacyKey)

        let env = makeEnv(KeelSchema.makeInMemoryContainer())

        XCTAssertFalse(env.hasCompletedOnboarding)
        XCTAssertNil(UserDefaults.standard.object(forKey: legacyKey))   // legacy flag cleared
        XCTAssertNil(Keychain.string(for: legacyKey))
    }

    /// Regression (review): upgrading from build 52, where the flag lived in the
    /// Keychain/UserDefaults, sent every existing user back through onboarding (which
    /// could overwrite her name and, via the reminders step, cancel her reminders). Her
    /// profile plus the old flag now carries over as onboarded, dated when she joined.
    /// (Uses the UserDefaults copy: the unsigned simulator has no Keychain.)
    func testUpgradingUserWithAProfileStaysOnboarded() {
        let container = KeelSchema.makeInMemoryContainer()
        let before = makeEnv(container)                       // build 52: profile, no date
        let profile = before.users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)
        XCTAssertNil(before.users.onboardingCompletedAt)
        UserDefaults.standard.set(true, forKey: legacyKey)    // build 52's flag

        let after = makeEnv(container)                        // first launch of build 53

        XCTAssertTrue(after.hasCompletedOnboarding)
        XCTAssertEqual(after.users.onboardingCompletedAt, profile.createdAt)
        XCTAssertNil(UserDefaults.standard.object(forKey: legacyKey))
        XCTAssertTrue(makeEnv(container).hasCompletedOnboarding)   // and on the launch after
        _ = before
    }

    /// Without the old flag, a profile alone (quit midway) still isn't onboarded.
    func testProfileWithoutTheLegacyFlagIsNotCarriedOver() {
        let container = KeelSchema.makeInMemoryContainer()
        let before = makeEnv(container)
        before.users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)
        XCTAssertFalse(makeEnv(container).hasCompletedOnboarding)
        _ = before
    }

    /// Finishing onboarding is recorded for this phone and read back on the next launch.
    func testFinishingOnboardingPersistsAcrossLaunches() {
        let container = KeelSchema.makeInMemoryContainer()
        let env = makeEnv(container)
        env.users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)

        env.markOnboarded()

        XCTAssertTrue(env.hasCompletedOnboarding)
        XCTAssertNotNil(env.users.onboardingCompletedAt)
        XCTAssertTrue(makeEnv(container).hasCompletedOnboarding)       // next launch
    }

    /// Quitting partway through (her name saved, flow not finished) means onboarding again.
    func testAProfileAloneIsNotOnboarded() {
        let container = KeelSchema.makeInMemoryContainer()
        makeEnv(container).users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)
        XCTAssertFalse(makeEnv(container).hasCompletedOnboarding)
    }

    /// Marking again (e.g. after a restore) keeps the original date.
    func testMarkingAgainKeepsTheFirstDate() {
        let env = makeEnv(KeelSchema.makeInMemoryContainer())
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        env.users.markOnboardingCompleted(at: first)
        env.users.markOnboardingCompleted(at: first.addingTimeInterval(86_400))
        XCTAssertEqual(env.users.onboardingCompletedAt, first)
    }

    /// Without any profile yet, marking still records it: it's this phone's (`DeviceState`,
    /// plan R5), so it needs no profile.
    func testMarkingWithNoProfileStillRecordsIt() {
        let container = KeelSchema.makeInMemoryContainer()
        let env = makeEnv(container)
        env.markOnboarded()
        XCTAssertNotNil(env.users.onboardingCompletedAt)
        XCTAssertNil(env.users.currentProfile())
        XCTAssertTrue(makeEnv(container).hasCompletedOnboarding)
    }

    /// Delete all my data: back to onboarding, now and on the next launch.
    func testDeleteAllMyDataReturnsToOnboarding() {
        let container = KeelSchema.makeInMemoryContainer()
        let env = makeEnv(container)
        env.markOnboarded()

        env.eraseAllData()

        XCTAssertFalse(env.hasCompletedOnboarding)
        XCTAssertFalse(makeEnv(container).hasCompletedOnboarding)
    }

    /// Restoring a backup (from inside the app) keeps this phone's onboarded record,
    /// which isn't part of the archive.
    func testRestoreKeepsThisPhonesOnboardedRecord() throws {
        let source = makeEnv(KeelSchema.makeInMemoryContainer())
        source.users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)
        let data = try BackupService.exportData(context: source.context)

        let container = KeelSchema.makeInMemoryContainer()
        let device = makeEnv(container)
        let onboardedAt = Date(timeIntervalSince1970: 1_700_000_000)
        device.users.markOnboardingCompleted(at: onboardedAt)

        try BackupService.restore(data: data, into: device.context)

        XCTAssertEqual(device.users.currentProfile()?.firstName, "Mischa")
        XCTAssertEqual(device.users.onboardingCompletedAt, onboardedAt)
        XCTAssertTrue(makeEnv(container).hasCompletedOnboarding)
    }

    /// An archive with no profile would leave none; the restore screen re-marks her.
    func testRestoreOfAnArchiveWithoutAProfileStaysOnboarded() throws {
        let empty = makeEnv(KeelSchema.makeInMemoryContainer())   // kept alive: owns its container
        let data = try BackupService.exportData(context: empty.context)
        let container = KeelSchema.makeInMemoryContainer()
        let device = makeEnv(container)
        device.markOnboarded()

        try BackupService.restore(data: data, into: device.context)
        device.markOnboarded()   // what BackupRestoreView does after a restore

        XCTAssertTrue(makeEnv(container).hasCompletedOnboarding)
    }
}
