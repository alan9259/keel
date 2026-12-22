import Foundation
import SwiftData

/// The models builds 53 to 61 wrote (none changed in between).
/// Frozen: never edit (docs/supabase-migration-plan.md, P1f). Written from the model sources by
/// a script; `SchemaVersionTests` checks it against `fixtures/schema/ios/1.0.0.txt`.
enum KeelSchemaV1: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] {
        [UserProfile.self, CheckIn.self, Symptom.self, CheckInSymptom.self, CycleEntry.self, Medication.self, MedicationLog.self, Insight.self, ChatMessage.self, ActivityLog.self, DailySummary.self, HealthSample.self, HealthActivitySample.self, HealthFlowSample.self]
    }

    @Model final class UserProfile {
        var id: UUID = UUID()
        var firstName: String = ""
        var lastName: String?
        var birthYear: Int?
        var mobile: String?
        var email: String?
        var periodsNotApplicableReason: String? = nil
        var hysterectomyRaw: String? = nil
        var hysterectomyYear: Int? = nil
        var appleUserID: String?
        var pathwayRaw: String?
        var healthKitAuthorized: Bool = false
        var onboardingCompletedAt: Date? = nil
        var trackingStartDate: Date = Date.now
        var region: String? = nil
        var localeID: String? = nil
        var timeZoneID: String? = nil
        var appVersion: String? = nil
        var deviceModel: String? = nil
        var osVersion: String? = nil
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class CheckIn {
        var id: UUID = UUID()
        var date: Date = Date.now
        var moodRaw: String = ""
        var energy: Int = 0
        var notes: String?
        var alcoholCount: Int?
        @Relationship(deleteRule: .cascade, inverse: \CheckInSymptom.checkIn) var symptomLinks: [CheckInSymptom]?
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class Symptom {
        var id: UUID = UUID()
        var name: String = ""
        var categoryRaw: String = ""
        var isCustom: Bool = false
        var isArchived: Bool = false
        var isDefaultChip: Bool = false
        @Relationship(deleteRule: .nullify, inverse: \CheckInSymptom.symptom) var checkInLinks: [CheckInSymptom]?
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class CheckInSymptom {
        var id: UUID = UUID()
        var checkIn: CheckIn?
        @Relationship(deleteRule: .nullify) var symptom: Symptom?
        var severity: Int = 1
        var sourceRaw: String = "manual"
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class CycleEntry {
        var id: UUID = UUID()
        var date: Date = Date.now
        var typeRaw: String = ""
        var flowLevelRaw: String?
        var sourceRaw: String = "manual"
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class Medication {
        var id: UUID = UUID()
        var name: String = ""
        var dosage: String = ""
        var doseAmount: Double?
        var doseUnitRaw: String?
        var timing: String = ""
        var methodRaw: String?
        var isActive: Bool = true
        var isTracked: Bool = true
        var autoLogDoses: Bool = false
        var scheduleKindRaw: String?
        var weekdaysMask: Int = 0
        var cycleLength: Int = 28
        var cyclePauseDays: Int = 7
        var cycleAnchor: Date?
        var doseTimesJSON: String?
        var doseTime: Date?
        var kindRaw: String = "supplement"
        var catalogGroupID: String?
        var frequencyRaw: String?
        var timeOfDayRaw: String?
        var date: Date?
        var doseChangedAt: Date?
        var stoppedAt: Date?
        var note: String?
        var isOffLabel: Bool = false
        var isCompounded: Bool = false
        @Relationship(deleteRule: .cascade, inverse: \MedicationLog.medication) var logs: [MedicationLog]?
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class MedicationLog {
        var id: UUID = UUID()
        var date: Date = Date.now
        var slot: String?
        var taken: Bool = false
        var medication: Medication?
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class Insight {
        var id: UUID = UUID()
        var title: String = ""
        var detail: String = ""
        var timeframe: String = ""
        var iconKey: String = ""
        var accentRaw: String = ""
        var generatedAt: Date = Date.now
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class ChatMessage {
        var id: UUID = UUID()
        var roleRaw: String = ""
        var text: String = ""
        var createdAt: Date = Date.now
        var ownerID: String = ""
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class ActivityLog {
        var id: UUID = UUID()
        var date: Date = Date.now
        var activityID: String = ""
        var amount: Double = 0
        var sourceRaw: String = "manual"
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class DailySummary {
        var id: UUID = UUID()
        var day: Date = Date.now
        var text: String = ""
        var sourceRaw: String = ""
        var signalsJSON: String?
        var generatedAt: Date = Date.now
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class HealthSample {
        var id: UUID = UUID()
        var typeID: String = ""
        var day: Date = Date.now
        var value: Double = 0
        var unit: String = ""
        var sourceRaw: String = ""
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "pendingUpload"
        init() {}
    }

    @Model final class HealthActivitySample {
        var id: UUID = UUID()
        var date: Date = Date.now
        var activityID: String = ""
        var amount: Double = 0
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "synced"
        init() {}
    }

    @Model final class HealthFlowSample {
        var id: UUID = UUID()
        var date: Date = Date.now
        var flowRaw: String = "unspecified"
        var ownerID: String = ""
        var createdAt: Date = Date.now
        var updatedAt: Date = Date.now
        var deletedAt: Date?
        var syncStatusRaw: String = "synced"
        init() {}
    }
}
