import XCTest
@testable import Keel

/// When Keel asks for an App Store review (`ReviewPrompt`): after two weeks and three days
/// of check-ins, straight after a new entry that wasn't a low or difficult day, at most
/// once per version and 120 days apart. Android's `ReviewPromptTest` ports these.
final class ReviewPromptTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_764_547_200) // 1 Dec 2025, 00:00 UTC
    private let day: TimeInterval = 86_400

    /// Someone who is due: onboarded 30 days ago, 10 days of check-ins, never asked,
    /// just saved a new "Good" entry.
    private func due() -> ReviewPrompt.Context {
        .init(now: now, onboardedAt: now - 30 * day, checkInDays: 10, savedMood: .good,
              isNewEntry: true, lastAskedAt: nil, lastAskedVersion: nil, appVersion: "1.0.1")
    }

    private func asks(_ change: (inout ReviewPrompt.Context) -> Void) -> Bool {
        var context = due()
        change(&context)
        return ReviewPrompt.shouldAsk(context)
    }

    func testAsksSomeoneWhoIsDue() {
        XCTAssertTrue(ReviewPrompt.shouldAsk(due()))
    }

    // MARK: She has used Keel a while

    func testNotInHerFirstTwoWeeks() {
        XCTAssertFalse(asks { $0.onboardedAt = now - 14 * day + 1 })
        XCTAssertTrue(asks { $0.onboardedAt = now - 14 * day })
    }

    func testNotBeforeThreeDaysOfCheckIns() {
        XCTAssertFalse(asks { $0.checkInDays = 2 })
        XCTAssertTrue(asks { $0.checkInDays = 3 })
    }

    func testNotBeforeSheHasFinishedOnboarding() {
        XCTAssertFalse(asks { $0.onboardedAt = nil })
    }

    // MARK: The moment

    func testNotStraightAfterALowOrDifficultDay() {
        XCTAssertFalse(asks { $0.savedMood = .difficult })
        XCTAssertFalse(asks { $0.savedMood = .low })
        for mood in [Mood.okay, .good, .great] {
            XCTAssertTrue(asks { $0.savedMood = mood }, mood.rawValue)
        }
    }

    func testNotWhenSheEditsAnEntry() {
        XCTAssertFalse(asks { $0.isNewEntry = false })
    }

    // MARK: How often

    func testOncePerVersion() {
        XCTAssertFalse(asks { $0.lastAskedVersion = "1.0.1"; $0.lastAskedAt = now - 400 * day })
    }

    func testANewVersionStillWaitsTheGapSinceTheLastAsk() {
        XCTAssertFalse(asks { $0.lastAskedVersion = "1.0.0"; $0.lastAskedAt = now - 120 * day + 1 })
        XCTAssertTrue(asks { $0.lastAskedVersion = "1.0.0"; $0.lastAskedAt = now - 120 * day })
    }
}

/// The app's side: the rule is fed her real records and settings, and an ask is recorded.
@MainActor
final class ReviewPromptEnvironmentTests: XCTestCase {

    private let keys = ["keel.reviewAskedAt", "keel.reviewAskedVersion"]

    override func setUp() { keys.forEach(UserDefaults.standard.removeObject(forKey:)) }
    override func tearDown() { keys.forEach(UserDefaults.standard.removeObject(forKey:)) }

    private func makeEnv(onboardedDaysAgo: Int?, checkInDays: Int) -> AppEnvironment {
        let env = AppEnvironment(container: KeelSchema.makeInMemoryContainer(), provider: NoopSyncProvider())
        env.users.upsertProfile(firstName: "there", email: nil, appleUserID: nil)
        if let days = onboardedDaysAgo { env.users.markOnboardingCompleted(at: Date.now.adding(days: -days)) }
        for offset in 0..<checkInDays {
            // Two on each day: days are counted, not entries.
            for hour in [9, 20] {
                env.checkIns.create(mood: .okay, energy: 50, notes: nil, symptoms: [],
                                    date: Date.now.startOfDay.adding(days: -offset).addingTimeInterval(Double(hour) * 3600))
            }
        }
        return env
    }

    func testAsksOnceSheHasUsedKeelAWhile() {
        let env = makeEnv(onboardedDaysAgo: 20, checkInDays: 3)
        XCTAssertTrue(env.shouldAskForReview(afterSaving: .good, isNewEntry: true))
        XCTAssertFalse(env.shouldAskForReview(afterSaving: .low, isNewEntry: true))
    }

    func testCountsDaysNotEntries() {
        let env = makeEnv(onboardedDaysAgo: 20, checkInDays: 2) // four entries, two days
        XCTAssertFalse(env.shouldAskForReview(afterSaving: .good, isNewEntry: true))
    }

    func testNotForSomeoneNew() {
        XCTAssertFalse(makeEnv(onboardedDaysAgo: 3, checkInDays: 3).shouldAskForReview(afterSaving: .good, isNewEntry: true))
        XCTAssertFalse(makeEnv(onboardedDaysAgo: nil, checkInDays: 3).shouldAskForReview(afterSaving: .good, isNewEntry: true))
    }

    func testAskingIsRememberedSoThisVersionDoesntAskAgain() {
        let env = makeEnv(onboardedDaysAgo: 20, checkInDays: 3)
        env.recordReviewAsked()
        XCTAssertEqual(env.settings.reviewAskedVersion, DeviceContext.shortVersion)
        XCTAssertNotNil(env.settings.reviewAskedAt)
        XCTAssertFalse(env.shouldAskForReview(afterSaving: .good, isNewEntry: true))
        // And it survives a relaunch (read back from UserDefaults).
        XCTAssertEqual(SettingsStore().reviewAskedVersion, DeviceContext.shortVersion)
    }

    /// "Delete all my data" starts her records again; it doesn't make Keel ask sooner.
    func testDeletingHerDataKeepsWhenKeelLastAsked() {
        let env = makeEnv(onboardedDaysAgo: 20, checkInDays: 3)
        env.recordReviewAsked()
        env.eraseAllData()
        XCTAssertEqual(env.settings.reviewAskedVersion, DeviceContext.shortVersion)
        XCTAssertNotNil(env.settings.reviewAskedAt)
    }
}
