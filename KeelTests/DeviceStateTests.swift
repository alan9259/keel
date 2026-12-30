import XCTest
import SwiftData
@testable import Keel

/// This phone's own state, apart from her profile (docs/supabase-migration-plan.md, P1d), and one
/// profile per account.
///
/// R5: builds up to 61 kept whether she'd onboarded and connected Apple Health on her profile, so a
/// synced profile would carry them to her next phone, which would then skip onboarding and its
/// Apple Health and reminders steps. They now live in `DeviceState`, which never syncs.
///
/// R12: each phone gave her profile a random id, so a second phone would upload a second profile.
/// Every phone now gives it `NaturalKeys.profileID`.
@MainActor
final class DeviceStateTests: XCTestCase {

    private var environments: [AppEnvironment] = []   // each owns its container; kept to the end

    override func tearDown() {
        environments.removeAll()
        super.tearDown()
    }

    private func makeEnv(_ container: ModelContainer) -> AppEnvironment {
        let env = AppEnvironment(container: container)
        environments.append(env)
        return env
    }

    private func users(_ context: ModelContext) -> UserRepository {
        UserRepository(context: context, ownerID: TestStore.ownerID)
    }

    private let joined = Date(timeIntervalSince1970: 1_736_928_000)    // 2025-01-15
    private let edited = Date(timeIntervalSince1970: 1_792_480_530)    // 2026-10-20
    private let onboarded = Date(timeIntervalSince1970: 1_736_931_600)

    /// A profile as builds up to 61 left it: a random id, this phone's state on it, uploaded.
    @discardableResult
    private func earlierProfile(in context: ModelContext, name: String = "Mischa", createdAt: Date? = nil,
                                connected: Bool = true, onboardedAt: Date? = nil, deletedAt: Date? = nil) -> UserProfile {
        let profile = UserProfile(firstName: name, lastName: "R", birthYear: 1977, mobile: "0400 000 000",
                                  email: "mischa@example.com", pathway: .both, ownerID: "test-owner",
                                  createdAt: createdAt ?? joined, updatedAt: edited, deletedAt: deletedAt,
                                  syncStatus: .synced)
        profile.legacyHealthKitAuthorized = connected
        profile.legacyOnboardingCompletedAt = onboardedAt
        context.insert(profile)
        return profile
    }

    // MARK: R5: this phone's state moves off her profile

    /// An earlier build's install keeps her onboarding and Apple Health connection, now this
    /// phone's, and her profile no longer holds them. Not her edit: the profile's `updatedAt` and
    /// sync status stay as they were.
    func testAnEarlierProfilesPhoneStateMovesToThisPhone() throws {
        let context = TestStore.makeContext()
        let profile = earlierProfile(in: context, onboardedAt: onboarded)
        try context.save()

        XCTAssertTrue(try UserRepository.adoptDeviceState(in: context))
        try context.save()

        XCTAssertEqual(users(context).onboardingCompletedAt, onboarded)
        XCTAssertTrue(users(context).healthKitAuthorized)
        XCTAssertFalse(profile.legacyHealthKitAuthorized)
        XCTAssertNil(profile.legacyOnboardingCompletedAt)
        XCTAssertEqual(profile.updatedAt, edited)
        XCTAssertEqual(profile.syncStatus, .synced)
        XCTAssertEqual(profile.firstName, "Mischa")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DeviceState>()), 1)
    }

    /// Once this phone has its record, a profile can't change it: the move happens once.
    func testThisPhonesRecordIsNeverTakenFromAProfileAgain() throws {
        let context = TestStore.makeContext()
        context.insert(DeviceState(onboardingCompletedAt: onboarded, healthKitAuthorized: false))
        let profile = earlierProfile(in: context, connected: true, onboardedAt: edited)
        try context.save()

        XCTAssertFalse(try UserRepository.adoptDeviceState(in: context))

        XCTAssertEqual(users(context).onboardingCompletedAt, onboarded)
        XCTAssertFalse(users(context).healthKitAuthorized)
        XCTAssertTrue(profile.legacyHealthKitAuthorized)   // untouched: nothing reads it
    }

    /// A fresh install has nothing to move: an empty record, not onboarded or connected.
    func testWithNoProfileThisPhoneStartsEmpty() throws {
        let context = TestStore.makeContext()
        XCTAssertTrue(try UserRepository.adoptDeviceState(in: context))
        XCTAssertNil(users(context).onboardingCompletedAt)
        XCTAssertFalse(users(context).healthKitAuthorized)
        XCTAssertFalse(try UserRepository.adoptDeviceState(in: context))
    }

    /// Several profiles (an archive can bring more than one): connected if a live one says so,
    /// onboarded at the earliest date a live one holds, as restore used to decide. A removed
    /// profile counts for neither.
    func testOnlyLiveProfilesCount() throws {
        let context = TestStore.makeContext()
        earlierProfile(in: context, connected: false, onboardedAt: edited)
        earlierProfile(in: context, name: "Second", connected: false, onboardedAt: onboarded)
        earlierProfile(in: context, name: "Removed", connected: true, onboardedAt: joined, deletedAt: edited)

        try UserRepository.adoptDeviceState(in: context)

        XCTAssertEqual(users(context).onboardingCompletedAt, onboarded)
        XCTAssertFalse(users(context).healthKitAuthorized)
        let profiles = try context.fetch(FetchDescriptor<UserProfile>())
        XCTAssertTrue(profiles.allSatisfy { !$0.legacyHealthKitAuthorized && $0.legacyOnboardingCompletedAt == nil })
    }

    /// Fails before P1d: connecting Apple Health and finishing onboarding touched her profile, which
    /// marked it for upload, so the next sync would have sent this phone's state to her others.
    func testThisPhonesStateNeverMarksHerProfileForUpload() throws {
        let context = TestStore.makeContext()
        let profile = earlierProfile(in: context, connected: false)
        try context.save()
        let repo = users(context)

        repo.setHealthKitAuthorized(true)
        repo.markOnboardingCompleted(at: onboarded)

        XCTAssertEqual(profile.updatedAt, edited)
        XCTAssertEqual(profile.syncStatus, .synced)
        XCTAssertTrue(repo.healthKitAuthorized)
        XCTAssertEqual(repo.onboardingCompletedAt, onboarded)
    }

    /// What syncs of her profile is hers: no Health connection, no onboarding, no phone details.
    func testHerProfileSyncsWithoutThisPhonesState() {
        let profile = UserProfile(firstName: "Mischa", pathway: .both, ownerID: "test-owner")
        profile.region = "AU"
        let fields = Set(profile.toRemoteRecord().fields.keys)
        for phoneField in ["healthKitAuthorized", "onboardingCompletedAt", "legacyHealthKitAuthorized",
                           "legacyOnboardingCompletedAt", "localeID", "timeZoneID", "appVersion",
                           "deviceModel", "osVersion", "health_kit_authorized", "onboarding_completed_at",
                           "apple_user_id", "appleUserID"] {
            XCTAssertFalse(fields.contains(phoneField), phoneField)
        }
        XCTAssertTrue(fields.isSuperset(of: ["first_name", "pathway_raw", "region", "tracking_start_date"]))
    }

    /// The R5 case: her profile arrives on a new phone (as a pull will bring it). The new phone
    /// still onboards and still asks about Apple Health, and when its onboarding saves her name it
    /// updates that profile rather than making a second.
    func testANewPhoneWithHerProfileStillOnboardsAndAsksAboutAppleHealth() throws {
        let first = makeEnv(KeelSchema.makeInMemoryContainer())
        first.users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)
        first.users.setHealthKitAuthorized(true)
        first.markOnboarded()
        let synced = try XCTUnwrap(first.users.currentProfile()).toRemoteRecord()

        let container = KeelSchema.makeInMemoryContainer()
        let second = makeEnv(container)
        RemoteApplier(context: second.context).apply([synced])

        let next = makeEnv(container)   // the new phone's next launch
        XCTAssertEqual(next.users.currentProfile()?.firstName, "Mischa")
        XCTAssertFalse(next.hasCompletedOnboarding)
        XCTAssertFalse(next.users.healthKitAuthorized)
        next.users.upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil)
        XCTAssertEqual(try next.context.fetchCount(FetchDescriptor<UserProfile>()), 1)
    }

    /// A restore leaves this phone's record exactly as it was, and doesn't add another.
    func testARestoreKeepsThisPhonesRecord() throws {
        let source = TestStore.makeContext()
        source.insert(UserProfile(firstName: "Mischa", ownerID: "test-owner"))
        try source.save()
        let data = try BackupService.exportData(context: source)

        let context = TestStore.makeContext()
        context.insert(DeviceState(onboardingCompletedAt: onboarded, healthKitAuthorized: true))
        try context.save()
        try BackupService.restore(data: data, into: context)

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DeviceState>()), 1)
        XCTAssertEqual(users(context).onboardingCompletedAt, onboarded)
        XCTAssertTrue(users(context).healthKitAuthorized)
    }

    /// Delete all my data removes this phone's record too, so she onboards again.
    func testDeleteAllMyDataRemovesThisPhonesRecord() throws {
        let container = KeelSchema.makeInMemoryContainer()
        let env = makeEnv(container)
        env.users.setHealthKitAuthorized(true)
        env.markOnboarded()

        env.eraseAllData()

        XCTAssertEqual(try env.context.fetchCount(FetchDescriptor<DeviceState>()), 0)
        let next = makeEnv(container)
        XCTAssertFalse(next.hasCompletedOnboarding)
        XCTAssertFalse(next.users.healthKitAuthorized)
    }

    // MARK: R12: one profile per account

    /// Fails on builds up to 1.0.1: each phone drew its own random id, so sync would keep two.
    func testEveryPhoneGivesHerProfileTheSameID() {
        let ids = (0..<2).map { _ in
            users(TestStore.makeContext()).upsertProfile(firstName: "Mischa", email: nil, appleUserID: nil).id
        }
        XCTAssertEqual(ids, [NaturalKeys.profileID, NaturalKeys.profileID])
        XCTAssertTrue(NameBasedUUID.isNameBased(NaturalKeys.profileID))
        let fromTheProfileScreen = users(TestStore.makeContext())
            .updateBasicInfo(firstName: "Mischa", lastName: nil, birthYear: nil, mobile: nil, email: nil)
        XCTAssertEqual(fromTheProfileScreen.id, NaturalKeys.profileID)
    }

    /// An earlier build's profile moves to the fixed id at launch, otherwise as it was.
    func testAnEarlierProfileMovesToTheFixedID() throws {
        let context = TestStore.makeContext()
        let profile = earlierProfile(in: context)
        try context.save()

        XCTAssertTrue(try NaturalKeys.giveRecordsTheirIDs(in: context))
        try context.save()

        XCTAssertEqual(profile.id, NaturalKeys.profileID)
        XCTAssertEqual(profile.updatedAt, edited)
        XCTAssertEqual(profile.syncStatus, .synced)
        XCTAssertEqual(profile.mobile, "0400 000 000")
        XCTAssertFalse(try NaturalKeys.giveRecordsTheirIDs(in: context))   // the second run changes nothing
    }

    /// Several profiles become the one the app shows (the oldest live one), so nothing she sees
    /// changes, even when another was edited later or a removed one is older.
    func testSeveralProfilesBecomeTheOneTheAppShows() throws {
        let context = TestStore.makeContext()
        earlierProfile(in: context, name: "Removed", createdAt: joined.addingTimeInterval(-86_400), deletedAt: edited)
        earlierProfile(in: context, name: "Mischa", createdAt: joined)
        let later = earlierProfile(in: context, name: "Later", createdAt: joined.addingTimeInterval(86_400))
        later.updatedAt = edited.addingTimeInterval(3_600)
        try context.save()
        XCTAssertEqual(users(context).currentProfile()?.firstName, "Mischa")

        try NaturalKeys.giveRecordsTheirIDs(in: context)
        try context.save()

        let profiles = try context.fetch(FetchDescriptor<UserProfile>())
        XCTAssertEqual(profiles.map(\.firstName), ["Mischa"])
        XCTAssertEqual(profiles.first?.id, NaturalKeys.profileID)
    }

    func testWhichProfileIsKept() {
        let older = Date(timeIntervalSince1970: 1_000), newer = Date(timeIntervalSince1970: 2_000)
        let a = UUID(uuidString: "00000000-0000-4000-8000-00000000000A")!
        let b = UUID(uuidString: "00000000-0000-4000-8000-00000000000B")!
        // A live one over a removed one, even a removed one that's older.
        XCTAssertTrue(NaturalKeys.profileKeptFirst((true, newer, false, a), (false, older, true, b)))
        // Then the older.
        XCTAssertTrue(NaturalKeys.profileKeptFirst((true, older, false, b), (true, newer, true, a)))
        // Then the one already on the fixed id, then a fixed order.
        XCTAssertTrue(NaturalKeys.profileKeptFirst((true, older, true, b), (true, older, false, a)))
        XCTAssertTrue(NaturalKeys.profileKeptFirst((true, older, false, a), (true, older, false, b)))
        XCTAssertFalse(NaturalKeys.profileKeptFirst((true, older, false, b), (true, older, false, a)))
    }

    /// A backup from an earlier build (or another phone) restores onto the fixed id.
    func testARestoredProfileTakesTheFixedID() throws {
        let source = TestStore.makeContext()
        earlierProfile(in: source)
        try source.save()
        let data = try BackupService.exportData(context: source)
        XCTAssertNotEqual(try BackupService.decode(data).profiles.first?.id, NaturalKeys.profileID)

        let context = TestStore.makeContext()
        try BackupService.restore(data: data, into: context)

        let profiles = try context.fetch(FetchDescriptor<UserProfile>())
        XCTAssertEqual(profiles.map(\.id), [NaturalKeys.profileID])
        XCTAssertEqual(profiles.first?.firstName, "Mischa")
    }
}
