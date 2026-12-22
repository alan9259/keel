import Foundation
import SwiftData

@Model
final class UserProfile: Syncable {
    // CloudKit mirroring (SwiftData `.automatic`) forbids unique constraints and
    // requires every attribute to be optional or carry a default. `id` keeps its
    // app-level uniqueness by always being set in `init`; the default just
    // satisfies CloudKit. The same applies to every model.
    /// `NaturalKeys.profileID` on every phone (plan R12, P1d), so her account has one profile
    /// however many phones she uses; the server keys it by owner and id.
    var id: UUID = UUID()
    var firstName: String = ""
    /// Optional basic details she can add on the Profile screen. All optional and
    /// defaulted (CloudKit-safe additive columns); none are required to use Keel.
    var lastName: String?
    /// Year of birth, not age, so the value never drifts. Age is derived for display.
    var birthYear: Int?
    /// Contact mobile number, stored as entered (no verification).
    var mobile: String?
    var email: String?
    /// Her own note when periods no longer apply (e.g. after menopause or surgery),
    /// in her words. When set, the GP summary's cycle block prints it instead of
    /// leaving that context blank. Only ever what she entered.
    var periodsNotApplicableReason: String? = nil
    /// Her hysterectomy answer (`Hysterectomy` raw value) and the year, if she knows it.
    /// Background only: recorded, never acted on.
    var hysterectomyRaw: String? = nil
    var hysterectomyYear: Int? = nil

    var hysterectomy: Hysterectomy? { hysterectomyRaw.flatMap(Hysterectomy.init(rawValue:)) }
    /// Stable Sign in with Apple user identifier — this is also the `ownerID`.
    var appleUserID: String?
    var pathwayRaw: String?
    /// Builds up to 61 kept this phone's Apple Health connection and onboarding date here.
    /// They're this phone's, not hers, so they now live in `DeviceState` (plan R5, P1d):
    /// `UserRepository.adoptDeviceState` moves them there once and clears these. Nothing else
    /// reads or writes them. Renamed so a stale read can't compile; `originalName` keeps the
    /// stored values through the migration.
    @Attribute(originalName: "healthKitAuthorized") var legacyHealthKitAuthorized: Bool = false
    @Attribute(originalName: "onboardingCompletedAt") var legacyOnboardingCompletedAt: Date? = nil
    var trackingStartDate: Date = Date.now

    /// Her region, from the phone's settings when she saved her details. Recorded so we can
    /// tailor content and help support; never used to identify the person. The phone's own
    /// details (language, time zone, app and OS version, model) aren't stored: a backup writes
    /// the current ones (`ExportingPhone`).
    var region: String? = nil

    // Syncable
    var ownerID: String = ""
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    var deletedAt: Date?
    var syncStatusRaw: String = SyncStatus.pendingUpload.rawValue

    init(
        id: UUID = UUID(),
        firstName: String,
        lastName: String? = nil,
        birthYear: Int? = nil,
        mobile: String? = nil,
        email: String? = nil,
        appleUserID: String? = nil,
        pathway: Pathway? = nil,
        trackingStartDate: Date = Date.now,
        ownerID: String,
        createdAt: Date = Date.now,
        updatedAt: Date = Date.now,
        deletedAt: Date? = nil,
        syncStatus: SyncStatus = .pendingUpload
    ) {
        self.id = id
        self.firstName = firstName
        self.lastName = lastName
        self.birthYear = birthYear
        self.mobile = mobile
        self.email = email
        self.appleUserID = appleUserID
        self.pathwayRaw = pathway?.rawValue
        self.trackingStartDate = trackingStartDate
        self.ownerID = ownerID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.syncStatusRaw = syncStatus.rawValue
    }

    var pathway: Pathway? {
        get { pathwayRaw.flatMap(Pathway.init(rawValue:)) }
        set { pathwayRaw = newValue?.rawValue }
    }

    /// Age derived from `birthYear` against the current year, so it never drifts in
    /// storage. Nil when no year is set.
    var age: Int? {
        guard let birthYear else { return nil }
        return UserProfile.age(fromBirthYear: birthYear)
    }

    static func age(fromBirthYear year: Int, now: Date = .now, calendar: Calendar = .current) -> Int {
        calendar.component(.year, from: now) - year
    }

    /// Convert an entered age into a stored year of birth.
    static func birthYear(fromAge age: Int, now: Date = .now, calendar: Calendar = .current) -> Int {
        calendar.component(.year, from: now) - age
    }
}
