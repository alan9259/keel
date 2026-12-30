import XCTest
import SwiftData
@testable import Keel

/// The Profile screen's logic: age ↔ birth-year conversion, the basic-info edit
/// round-trip, and the ownership re-stamp that carries her data over when a local
/// identity is upgraded to a Sign in with Apple account.
@MainActor
final class ProfileTests: XCTestCase {

    private let cal = TestStore.utcCalendar
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 8, day: 21))! }

    // MARK: Age ↔ birth year

    func testAgeAndBirthYearAreInverse() {
        XCTAssertEqual(UserProfile.birthYear(fromAge: 49, now: now, calendar: cal), 1977)
        XCTAssertEqual(UserProfile.age(fromBirthYear: 1977, now: now, calendar: cal), 49)
    }

    func testDerivedAgeUsesStoredBirthYear() {
        let p = UserProfile(firstName: "Mischa", birthYear: 1977, ownerID: "o")
        // `age` uses the current year; assert it matches the same derivation.
        XCTAssertEqual(p.age, UserProfile.age(fromBirthYear: 1977))
        let none = UserProfile(firstName: "Mischa", ownerID: "o")
        XCTAssertNil(none.age)
    }

    // MARK: updateBasicInfo

    func testUpdateBasicInfoRoundTripsAndClears() {
        let ctx = TestStore.makeContext()
        let repo = UserRepository(context: ctx, ownerID: TestStore.ownerID)
        repo.upsertProfile(firstName: "there", email: nil, appleUserID: nil) // a skipped-sign-up profile

        repo.updateBasicInfo(firstName: "Mischa", lastName: "Reed", birthYear: 1977,
                             mobile: "0400 000 000", email: "m@example.com")
        let saved = repo.currentProfile()
        XCTAssertEqual(saved?.firstName, "Mischa")
        XCTAssertEqual(saved?.lastName, "Reed")
        XCTAssertEqual(saved?.birthYear, 1977)
        XCTAssertEqual(saved?.mobile, "0400 000 000")
        XCTAssertEqual(saved?.email, "m@example.com")

        // nil clears the optional fields (the form is the source of truth).
        repo.updateBasicInfo(firstName: "Mischa", lastName: nil, birthYear: nil, mobile: nil, email: nil)
        let cleared = repo.currentProfile()
        XCTAssertNil(cleared?.lastName)
        XCTAssertNil(cleared?.birthYear)
        XCTAssertNil(cleared?.mobile)
        XCTAssertNil(cleared?.email)

        // A blank first name is ignored, so she's never left unnamed.
        repo.updateBasicInfo(firstName: "   ", lastName: nil, birthYear: nil, mobile: nil, email: nil)
        XCTAssertEqual(repo.currentProfile()?.firstName, "Mischa")
    }

    func testUpdateBasicInfoCreatesAProfileIfNoneExists() {
        let ctx = TestStore.makeContext()
        let repo = UserRepository(context: ctx, ownerID: TestStore.ownerID)
        XCTAssertNil(repo.currentProfile())
        repo.updateBasicInfo(firstName: "Mischa", lastName: nil, birthYear: nil, mobile: nil, email: nil)
        XCTAssertEqual(repo.currentProfile()?.firstName, "Mischa")
    }

    // MARK: Ownership re-stamp (signing in to back up and sync, plan §5 step 3)

    func testSigningInMovesHerRowsAndLeavesBuiltInsAlone() {
        let ctx = TestStore.makeContext()
        let account = "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00"

        ctx.insert(CheckIn(date: now, mood: .okay, energy: 50, ownerID: "local-abc"))
        ctx.insert(ActivityLog(date: now, activityID: "sleep", amount: 7, ownerID: "local-abc"))
        ctx.insert(HealthSample(typeID: "restingHeartRate", day: now, value: 60, unit: "bpm", ownerID: "local-abc"))
        // An early TestFlight build's Apple id is hers too (plan §5, group B).
        ctx.insert(UserProfile(firstName: "Mischa", ownerID: "001234.abcdef.0001"))
        // A built-in symptom (empty ownerID) is reference data and isn't swept up.
        ctx.insert(Symptom(name: "Hot flushes", category: .body, isCustom: false, ownerID: ""))
        try? ctx.save()

        XCTAssertEqual(OwnershipMigration.adopt(account: account, in: ctx), 4)

        let checkIns = (try? ctx.fetch(FetchDescriptor<CheckIn>())) ?? []
        XCTAssertTrue(checkIns.allSatisfy { $0.ownerID == account })
        XCTAssertEqual((try? ctx.fetch(FetchDescriptor<UserProfile>()))?.first?.ownerID, account)
        XCTAssertEqual((try? ctx.fetch(FetchDescriptor<Symptom>()))?.first?.ownerID, "")
        XCTAssertTrue(checkIns.allSatisfy { $0.syncStatus == .pendingUpload })
    }

    /// R9: signing in keeps each row's edit time, so a second phone merges by when things were
    /// really edited. Builds up to 1.1.0 set every row's time to the moment she signed in.
    func testSigningInKeepsWhenEachRowWasEdited() {
        let ctx = TestStore.makeContext()
        let edited = now.addingTimeInterval(-86_400 * 30)
        ctx.insert(CheckIn(date: edited, mood: .okay, energy: 50, ownerID: "local-abc", createdAt: edited, updatedAt: edited))
        try? ctx.save()

        OwnershipMigration.adopt(account: "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00", in: ctx)

        XCTAssertEqual((try? ctx.fetch(FetchDescriptor<CheckIn>()))?.first?.updatedAt, edited)
    }

    /// R14: rows every iPhone marked "synced" although nothing was ever sent are queued anyway.
    func testSigningInQueuesRowsAlreadyMarkedSynced() {
        let ctx = TestStore.makeContext()
        ctx.insert(CheckIn(date: now, mood: .okay, energy: 50, ownerID: "local-abc", syncStatus: .synced))
        try? ctx.save()

        OwnershipMigration.adopt(account: "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00", in: ctx)

        XCTAssertEqual((try? ctx.fetch(FetchDescriptor<CheckIn>()))?.first?.syncStatus, .pendingUpload)
    }

    func testSigningInWithNoAccountChangesNothing() {
        let ctx = TestStore.makeContext()
        ctx.insert(CheckIn(date: now, mood: .okay, energy: 50, ownerID: "local-abc"))
        try? ctx.save()
        XCTAssertEqual(OwnershipMigration.adopt(account: "", in: ctx), 0)
        XCTAssertEqual((try? ctx.fetch(FetchDescriptor<CheckIn>()))?.first?.ownerID, "local-abc")
    }
}
