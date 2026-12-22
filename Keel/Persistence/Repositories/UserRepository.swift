import Foundation
import SwiftData

@MainActor
protocol UserRepositoring {
    func currentProfile() -> UserProfile?
    @discardableResult
    func upsertProfile(firstName: String, email: String?, appleUserID: String?) -> UserProfile
    @discardableResult
    func updateBasicInfo(firstName: String, lastName: String?, birthYear: Int?, mobile: String?, email: String?) -> UserProfile
    func setPathway(_ pathway: Pathway)
    /// This phone's Apple Health connection and onboarding date (`DeviceState`, plan R5).
    var healthKitAuthorized: Bool { get }
    var onboardingCompletedAt: Date? { get }
    func setHealthKitAuthorized(_ authorized: Bool)
    func setPeriodsNotApplicableReason(_ reason: String?)
    func setHysterectomy(_ answer: Hysterectomy?, year: Int?)
    func markOnboardingCompleted(at date: Date)
}

@MainActor
struct UserRepository: UserRepositoring {
    let context: ModelContext
    let ownerID: OwnerIDProvider

    /// Her profile. Normally the only one; if an archive ever brought in several, the
    /// oldest is used, so the answer is the same on every read.
    func currentProfile() -> UserProfile? {
        var descriptor = FetchDescriptor<UserProfile>(
            predicate: #Predicate { $0.deletedAt == nil },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    @discardableResult
    func upsertProfile(firstName: String, email: String?, appleUserID: String?) -> UserProfile {
        if let existing = currentProfile() {
            existing.firstName = firstName
            if let email { existing.email = email }
            if let appleUserID { existing.appleUserID = appleUserID }
            stampContext(existing)
            existing.touch()
            save()
            return existing
        }
        let profile = UserProfile(
            id: NaturalKeys.profileID,
            firstName: firstName,
            email: email,
            appleUserID: appleUserID,
            ownerID: ownerID()
        )
        stampContext(profile)
        context.insert(profile)
        save()
        return profile
    }

    /// Save the basic details she edits on the Profile screen. Optional fields are
    /// written exactly as given (nil clears them), so the form is the source of truth;
    /// a blank first name is ignored so she's never left unnamed. Creates a profile if
    /// somehow none exists yet (every onboarding path makes one, so this is defensive).
    @discardableResult
    func updateBasicInfo(firstName: String, lastName: String?, birthYear: Int?, mobile: String?, email: String?) -> UserProfile {
        let trimmedName = firstName.trimmingCharacters(in: .whitespaces)
        let profile = currentProfile() ?? {
            let created = UserProfile(id: NaturalKeys.profileID, firstName: trimmedName.nilIfEmpty ?? "there", ownerID: ownerID())
            context.insert(created)
            return created
        }()
        if let name = trimmedName.nilIfEmpty { profile.firstName = name }
        profile.lastName = lastName
        profile.birthYear = birthYear
        profile.mobile = mobile
        profile.email = email
        stampContext(profile)
        profile.touch()
        save()
        return profile
    }

    /// Her note for when periods no longer apply (blank clears it). Stored trimmed,
    /// exactly as she entered it, for the GP summary's cycle block.
    func setPeriodsNotApplicableReason(_ reason: String?) {
        guard let profile = currentProfile() else { return }
        profile.periodsNotApplicableReason = reason?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        profile.touch()
        save()
    }

    /// Her hysterectomy answer (nil clears it). The year is kept only for a "yes" answer.
    func setHysterectomy(_ answer: Hysterectomy?, year: Int?) {
        guard let profile = currentProfile() else { return }
        profile.hysterectomyRaw = answer?.rawValue
        profile.hysterectomyYear = (answer?.allowsYear == true) ? year : nil
        profile.touch()
        save()
    }

    /// Record her region from the phone's settings, refreshed whenever she saves her details.
    /// The phone's other details aren't stored on her profile (plan R5): a backup writes the
    /// current ones.
    private func stampContext(_ profile: UserProfile) {
        profile.region = DeviceContext.region
    }

    func setPathway(_ pathway: Pathway) {
        guard let profile = currentProfile() else { return }
        profile.pathway = pathway
        profile.touch()
        save()
    }

    // MARK: This phone (`DeviceState`)

    /// This phone's own state. There's one per store; it's made on first use.
    func deviceState() -> DeviceState {
        if let existing = try? context.fetch(FetchDescriptor<DeviceState>()).first { return existing }
        let created = DeviceState()
        context.insert(created)
        return created
    }

    var healthKitAuthorized: Bool {
        (try? context.fetch(FetchDescriptor<DeviceState>()).first)?.healthKitAuthorized ?? false
    }

    var onboardingCompletedAt: Date? {
        (try? context.fetch(FetchDescriptor<DeviceState>()).first)?.onboardingCompletedAt
    }

    /// Her Connect (or Disconnect) tap for Apple Health on this phone. Not her profile's, so it
    /// doesn't mark the profile for upload.
    func setHealthKitAuthorized(_ authorized: Bool) {
        deviceState().healthKitAuthorized = authorized
        save()
    }

    /// Record that she finished onboarding on this phone. Keeps the first date if already set.
    func markOnboardingCompleted(at date: Date = .now) {
        let device = deviceState()
        guard device.onboardingCompletedAt == nil else { return }
        device.onboardingCompletedAt = date
        save()
    }

    /// Builds up to 61 kept this phone's Apple Health connection and onboarding date on her
    /// profile. Moves them into `DeviceState` (plan R5, P1d) and clears them there, so a synced
    /// profile can never carry them to another phone. Runs at launch before anything reads
    /// either; once this phone has a `DeviceState` it does nothing. Connected if any profile
    /// says so, onboarded at the earliest date any holds, as restore used to decide. Returns
    /// whether it changed anything (the caller saves).
    @discardableResult
    nonisolated static func adoptDeviceState(in context: ModelContext) throws -> Bool {
        guard try context.fetchCount(FetchDescriptor<DeviceState>()) == 0 else { return false }
        let profiles = try context.fetch(FetchDescriptor<UserProfile>())
        let live = profiles.filter { $0.deletedAt == nil }
        context.insert(DeviceState(
            onboardingCompletedAt: live.compactMap(\.legacyOnboardingCompletedAt).min(),
            healthKitAuthorized: live.contains { $0.legacyHealthKitAuthorized }
        ))
        // Not her edit: updatedAt and the sync status stay as they are.
        for profile in profiles {
            profile.legacyHealthKitAuthorized = false
            profile.legacyOnboardingCompletedAt = nil
        }
        return true
    }

    private func save() { try? context.save() }
}
