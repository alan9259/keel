import XCTest
import SwiftData
@testable import Keel

/// End-to-end backup round-trip across the two-store setup: seed data, export to the
/// `.keelbackup` payload, then wipe-and-restore into the store and confirm her records
/// (and imported vitals from the health store) come back with relationships intact.
/// Automates what the on-sim backup probe checks by hand.
@MainActor
final class BackupRoundTripTests: XCTestCase {

    func testExportThenRestoreRoundTripsHerData() throws {
        let context = TestStore.makeContext()
        let owner = TestStore.ownerID()
        let day = Date.now.startOfDay

        let sleep = Symptom(name: "Trouble sleeping", category: .sleep, isCustom: false, ownerID: owner)
        context.insert(sleep)
        let checkIn = CheckIn(date: day, mood: .okay, energy: 60, ownerID: owner)
        context.insert(checkIn)
        context.insert(CheckInSymptom(checkIn: checkIn, symptom: sleep, severity: 2, source: .manual, ownerID: owner))
        context.insert(Medication(name: "Oestrogel", dosage: "2 pumps", timing: "Morning", kind: .treatment, ownerID: owner))
        context.insert(CycleEntry(date: day, type: .periodStart, flowLevel: .medium, source: .manual, ownerID: owner))
        context.insert(HealthSample(typeID: "restingHeartRate", day: day, value: 60, unit: "bpm", ownerID: owner))
        try context.save()

        // Export -> encoded payload -> wipe + restore into the same store.
        let data = try BackupService.exportData(context: context)
        let summary = try BackupService.restore(data: data, into: context)

        XCTAssertEqual(summary.checkIns, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CheckIn>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Medication>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CycleEntry>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<HealthSample>()).count, 1) // health store round-trips

        // The check-in keeps its symptom link through the round-trip.
        let restored = try context.fetch(FetchDescriptor<CheckIn>()).first
        XCTAssertEqual(restored?.symptoms.count, 1)
        XCTAssertEqual(restored?.symptoms.first?.name, "Trouble sleeping")
    }

    // MARK: Apple Health connection is per-device, not restored from the archive

    /// Builds a backup payload from a phone connected to Apple Health.
    private func connectedBackupData() throws -> Data {
        let source = TestStore.makeContext()
        source.insert(UserProfile(firstName: "Mischa", ownerID: TestStore.ownerID()))
        source.insert(DeviceState(healthKitAuthorized: true))
        try source.save()
        let data = try BackupService.exportData(context: source)
        XCTAssertEqual(try BackupService.decode(data).profiles.first?.healthKitAuthorized, true)   // it says so
        return data
    }

    /// Regression: restoring a backup made while connected onto a fresh install used to
    /// switch syncing on, so the next foreground sync raised the HealthKit prompt
    /// without her tapping Connect. A device that isn't connected stays disconnected.
    func testRestoreDoesNotConnectAppleHealthOnAFreshDevice() throws {
        let fresh = TestStore.makeContext()
        try BackupService.restore(data: try connectedBackupData(), into: fresh)

        let profile = try fresh.fetch(FetchDescriptor<UserProfile>()).first
        XCTAssertEqual(profile?.firstName, "Mischa")          // her profile still restores
        XCTAssertFalse(UserRepository(context: fresh, ownerID: TestStore.ownerID).healthKitAuthorized)   // but not the device's Health grant
    }

    /// Restoring on a device that is already connected keeps it connected.
    func testRestoreKeepsThisDevicesExistingConnection() throws {
        let device = TestStore.makeContext()
        device.insert(UserProfile(firstName: "Mischa", ownerID: TestStore.ownerID()))
        device.insert(DeviceState(healthKitAuthorized: true))
        try device.save()

        let source = TestStore.makeContext()
        source.insert(UserProfile(firstName: "Mischa", ownerID: TestStore.ownerID()))
        try source.save()
        try BackupService.restore(data: try BackupService.exportData(context: source), into: device)

        XCTAssertTrue(UserRepository(context: device, ownerID: TestStore.ownerID).healthKitAuthorized)
    }

    // MARK: Medicine settings

    /// Regression (Android port decision D1, found again by the P1h golden backup): a backup
    /// left out whether a medicine is tracked, set to auto-log, or stopped, so a restore showed
    /// an untracked medicine on Home, stopped auto-logging and lost the stop date. Android's
    /// backup always carried them.
    func testRestoreKeepsTrackingAutoLogAndTheStopDate() throws {
        let owner = TestStore.ownerID()
        let stopped = Date(timeIntervalSince1970: 1_790_000_000)  // whole seconds, as the archive keeps them
        let source = TestStore.makeContext()
        source.insert(Medication(name: "Magnesium", dosage: "400mg", timing: "Evening", isActive: false,
                                 isTracked: false, autoLogDoses: true, stoppedAt: stopped, ownerID: owner))
        try source.save()

        let device = TestStore.makeContext()
        try BackupService.restore(data: try BackupService.exportData(context: source), into: device)

        let medicine = try XCTUnwrap(try device.fetch(FetchDescriptor<Medication>()).first)
        XCTAssertFalse(medicine.isTracked)
        XCTAssertTrue(medicine.autoLogDoses)
        XCTAssertEqual(medicine.stoppedAt, stopped)
    }

    /// Archives from before these were kept still restore, with the defaults a new medicine gets.
    func testOlderBackupsWithoutMedicineSettingsGetTheDefaults() throws {
        let archive = """
        {"version":1,"exportedAt":"2026-10-22T09:30:45Z","appVersion":"1.0","profiles":[],"symptoms":[],
         "checkIns":[],"checkInSymptoms":[],"cycleEntries":[],"medicationLogs":[],"insights":[],
         "activityLogs":[],"chatMessages":[],"dailySummaries":[],"healthSamples":[],
         "medications":[{"id":"AAAAAAAA-0000-0000-0000-000000000001","name":"Magnesium","dosage":"400mg",
           "timing":"Evening","isActive":true,"ownerID":"local-TEST","createdAt":"2026-10-01T09:00:00Z",
           "updatedAt":"2026-10-01T09:00:00Z","syncStatusRaw":"pendingUpload"}]}
        """
        let device = TestStore.makeContext()
        try BackupService.restore(data: Data(archive.utf8), into: device)

        let medicine = try XCTUnwrap(try device.fetch(FetchDescriptor<Medication>()).first)
        XCTAssertTrue(medicine.isTracked)
        XCTAssertFalse(medicine.autoLogDoses)
        XCTAssertNil(medicine.stoppedAt)
    }
}
