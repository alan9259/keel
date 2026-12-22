// Writes fixtures/sync/golden.keelbackup with Swift's own JSONEncoder, using the iOS backup
// structs (KeelBackupStructs.swift, extracted from the iOS source by extract_structs.py).
//
// The golden dataset for the Supabase work (docs/supabase-migration-plan.md §12, P1h): every
// record type the backup carries, in the shape today's apps write (every field present, valid
// raw values only, whole-second dates), with the edge cases sync has to get right. Both suites
// restore it and export it again unchanged (iOS SharedFixtureTests, Android GoldenBackupTests).
// Legacy shapes stay in fixtures/backup/v1-ios-sample.keelbackup.
// Built-ins have the ids every phone gives them (plan P1b), as every export from 1.1.0 does.
// No two doses, activities or period days share a key (P1c): 1.1.0 never writes them, and the
// shipped builds' exports (fixtures/upgrade/) hold the old golden's two duplicates for the merge.
//
// "The shape today's apps write" was checked against the code on 21 Dec 2026: moving or hiding a
// built-in chip gives it a new updatedAt and records her choice (plan P1b, 22 Dec 2026; the backup
// carries how the chip looks, and a restore reads her choice back from it), while her own symptom
// is marked pending with a new updatedAt; unticking a dose soft-deletes it (nothing
// writes taken: false); deleting a medicine sets isActive false and leaves its doses; deleting a
// check-in tombstones its links; saving a schedule always fills weekdaysMask (the slots' days),
// doseTimesJSON, and doseTime (the first timed dose, on the day it was saved); dose and activity
// dates are the start of a local day.
import CryptoKit
import Foundation

func d(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
func u(_ n: Int) -> UUID { UUID(uuidString: String(format: "601DE000-0000-4000-8000-%012X", n))! }
let owner = "local-0B5E1A2C-6D7E-4F80-9A1B-2C3D4E5F6A7B"
let created = d("2025-01-15T08:00:00Z")
let edited = d("2026-10-20T07:15:30Z")       // 6:15 pm on Tue 20 Oct, Sydney

// Sydney days. Daylight saving starts on Sunday 4 Oct 2026 (+10 to +11).
let sat3Oct = d("2026-10-02T14:00:00Z")      // midnight starting Sat 3 Oct, AEST
let mon5Oct = d("2026-10-04T13:00:00Z")      // midnight starting Mon 5 Oct, AEDT
let tue6Oct = d("2026-10-05T13:00:00Z")
let lateTue = d("2026-10-06T12:59:59Z")      // 11:59:59 pm on Tue 6 Oct
let earlyWed = d("2026-10-06T13:00:00Z")     // midnight starting Wed 7 Oct
let longAgo = d("2025-03-09T13:00:00Z")      // Mon 10 Mar 2025, AEDT

// Dose times, as the iOS slot encoder writes them. A schedule with no time still has one slot.
let gelMorning = "8D1F2A3B-4C5D-4E6F-8A7B-9C0D1E2F3A4B"
let gelEvening = "1E2F3A4B-5C6D-4E7F-8A9B-0C1D2E3F4A5B"
let gelTimes = "[{\"id\":\"\(gelMorning)\",\"weekdays\":[1,2,3,4,5,6,7],\"hour\":8,\"minute\":0},{\"id\":\"\(gelEvening)\",\"weekdays\":[1,2,3,4,5,6,7],\"hour\":20,\"minute\":30}]"
let patchSlot = "3A4B5C6D-7E8F-4A9B-8C0D-1E2F3A4B5C6D"
let patchTimes = "[{\"id\":\"\(patchSlot)\",\"weekdays\":[2,5],\"hour\":9,\"minute\":0}]"
func untimed(_ id: String) -> String { "[{\"id\":\"\(id)\",\"weekdays\":[1,2,3,4,5,6,7]}]" }

// Built-ins carry the id every phone gives them (plan P1b), from fixtures/sync/builtin-symptom-ids.json.
struct BuiltInIDs: Decodable { struct Entry: Decodable { let name: String; let id: UUID }; let builtIns: [Entry] }
let builtInIDs: [String: UUID] = {
    let data = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
    return Dictionary(uniqueKeysWithValues: try! JSONDecoder().decode(BuiltInIDs.self, from: data).builtIns.map { ($0.name, $0.id) })
}()
let builtInNames = [0x10: "Hot flushes", 0x11: "Night sweats", 0x12: "Palpitations", 0x13: "Vaginal dryness", 0x14: "Restless legs"]
func symptomID(_ n: Int) -> UUID { builtInNames[n].map { builtInIDs[$0]! } ?? u(n) }

func symptom(_ n: Int, _ name: String, _ category: String, custom: Bool = false, archived: Bool = false,
             chip: Bool = false, changed: Bool = false, deleted: Date? = nil) -> SymptomDTO {
    precondition(custom == (builtInNames[n] == nil) && (custom || builtInNames[n] == name), "builtInNames is out of date")
    // Built-ins are reference data (no owner, never uploaded), even once she moves or hides one.
    let pending = custom
    return SymptomDTO(id: symptomID(n), name: name, categoryRaw: category, isCustom: custom, isArchived: archived, isDefaultChip: chip,
                      ownerID: custom ? owner : "", createdAt: created, updatedAt: deleted ?? (custom || changed ? edited : created),
                      deletedAt: deleted, syncStatusRaw: pending ? "pendingUpload" : "synced")
}

func checkIn(_ n: Int, _ date: Date, _ mood: String, _ energy: Int, notes: String? = nil, alcohol: Int? = nil,
             createdAt: Date? = nil, deleted: Date? = nil, synced: Bool = false) -> CheckInDTO {
    CheckInDTO(id: u(n), date: date, moodRaw: mood, energy: energy, notes: notes, alcoholCount: alcohol,
               ownerID: owner, createdAt: createdAt ?? date, updatedAt: deleted ?? createdAt ?? date, deletedAt: deleted,
               syncStatusRaw: synced ? "synced" : "pendingUpload")
}

func link(_ n: Int, _ checkIn: Int, _ symptom: Int, _ severity: Int, source: String = "manual", deleted: Date? = nil) -> CheckInSymptomDTO {
    CheckInSymptomDTO(id: u(n), checkInID: u(checkIn), symptomID: symptomID(symptom), severity: severity, sourceRaw: source,
                      ownerID: owner, createdAt: created, updatedAt: deleted ?? created, deletedAt: deleted,
                      syncStatusRaw: "pendingUpload")
}

// Doses, activities and period days have their key's id (plan P1c): uuid5 of the key, with the day
// as a Sydney calendar date. Each carries that day too (P1e), as 1.1.0 writes it. Written here independently of either app; both suites restore and export
// the golden unchanged, so both derive the same ids. fixtures/sync/natural-keys.json has the format.
let naturalKeys = UUID(uuidString: "D61EF20F-ABEB-4418-B95E-5ED08F056462")!
func uuid5(_ namespace: UUID, _ name: String) -> UUID {
    let space = withUnsafeBytes(of: namespace.uuid) { Array($0) }
    var b = Array(Insecure.SHA1.hash(data: space + Array(name.utf8)).prefix(16))
    b[6] = (b[6] & 0x0F) | 0x50
    b[8] = (b[8] & 0x3F) | 0x80
    return b.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
}
let sydneyDays: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "Australia/Sydney"); f.dateFormat = "yyyy-MM-dd"
    return f
}()
func key(_ parts: String...) -> UUID { uuid5(naturalKeys, parts.joined(separator: "|")) }

func cycle(_ n: Int, _ date: Date, _ type: String, _ flow: String?, deleted: Date? = nil) -> CycleEntryDTO {
    CycleEntryDTO(id: key("cycle-entry", type, sydneyDays.string(from: date)), date: date, day: sydneyDays.string(from: date), typeRaw: type, flowLevelRaw: flow, sourceRaw: "manual",
                  ownerID: owner, createdAt: date, updatedAt: deleted ?? date, deletedAt: deleted, syncStatusRaw: "pendingUpload")
}

func dose(_ n: Int, _ date: Date, _ medicine: Int, slot: String?, deleted: Date? = nil) -> MedicationLogDTO {
    MedicationLogDTO(id: key("medication-log", u(medicine).uuidString, sydneyDays.string(from: date), slot ?? ""),
                     date: date, day: sydneyDays.string(from: date), slot: slot, taken: true, medicationID: u(medicine),
                     ownerID: owner, createdAt: date, updatedAt: deleted ?? date, deletedAt: deleted, syncStatusRaw: "pendingUpload")
}

func activity(_ n: Int, _ date: Date, _ id: String, _ amount: Double, source: String = "manual", deleted: Date? = nil) -> ActivityLogDTO {
    ActivityLogDTO(id: key("activity-log", id, sydneyDays.string(from: date)), date: date, day: sydneyDays.string(from: date), activityID: id, amount: amount, sourceRaw: source,
                   ownerID: owner, createdAt: date, updatedAt: deleted ?? date, deletedAt: deleted, syncStatusRaw: "pendingUpload")
}

func reading(_ n: Int, _ type: String, _ day: Date, _ value: Double, _ unit: String) -> HealthSampleDTO {
    HealthSampleDTO(id: u(n), typeID: type, day: day, value: value, unit: unit, sourceRaw: "healthKit",
                    ownerID: owner, createdAt: day, updatedAt: day, deletedAt: nil, syncStatusRaw: "synced")
}

let backup = KeelBackup(
    version: 1, exportedAt: d("2026-12-21T10:00:00Z"), appVersion: "1.0.1",
    profiles: [ProfileDTO(
        // On the id every phone gives her profile (plan P1d, R12). healthKitAuthorized and the
        // phone details describe the phone that made the export: a restore never takes them, and
        // the next export writes that phone's own (the round-trip tests leave them out).
        id: key("user-profile"), firstName: "Mischa", email: "mischa@example.com", appleUserID: "001234.0a1b2c3d4e5f.0123",
        pathwayRaw: "both", healthKitAuthorized: false, trackingStartDate: d("2025-01-14T13:00:00Z"),
        lastName: "R", birthYear: 1977, mobile: "0400 000 000", periodsNotApplicableReason: "Hysterectomy in 2019",
        hysterectomyRaw: "yesOvariesKept", hysterectomyYear: 2019, region: "AU", localeID: "en_AU",
        timeZoneID: "Australia/Sydney", appVersion: "1.0.1 (61)", deviceModel: "iPhone17,1", osVersion: "iOS 26.5",
        ownerID: owner, createdAt: created, updatedAt: edited, deletedAt: nil, syncStatusRaw: "pendingUpload")],
    symptoms: [
        symptom(0x10, "Hot flushes", "body", chip: true),
        symptom(0x11, "Night sweats", "sleep", chip: true),
        symptom(0x12, "Palpitations", "mood", changed: true),          // a built-in she moved to another group
        symptom(0x13, "Vaginal dryness", "intimacy"),                  // the sensitive group
        symptom(0x14, "Restless legs", "sleep", archived: true, changed: true),  // a built-in she hid
        symptom(0x15, "Sore heels after walking", "aches", custom: true),
        symptom(0x16, "Ringing ears", "mood", custom: true, archived: true),
        symptom(0x17, "Itchy shins", "skin", custom: true, deleted: d("2026-10-10T02:00:00Z")),
    ],
    checkIns: [
        // Three on one day, with notes that test quoting, line breaks and emoji.
        checkIn(0x20, d("2026-10-02T21:30:00Z"), "low", 30, notes: "Woke at 3am \"again\".\nHot flush 😓", alcohol: 0),
        checkIn(0x21, d("2026-10-03T03:05:00Z"), "okay", 55, notes: "Better after a walk, café with Jo"),
        checkIn(0x22, d("2026-10-03T10:45:00Z"), "difficult", 0, alcohol: 3),
        // Either side of the daylight saving change, and either side of midnight.
        checkIn(0x23, mon5Oct, "good", 70, alcohol: nil),
        checkIn(0x24, lateTue, "great", 100, notes: "Best sleep in weeks"),
        checkIn(0x25, earlyWed, "okay", 50, synced: true),
        // From long ago; one she deleted (its link is tombstoned with it); one added later for a past day.
        checkIn(0x26, longAgo, "low", 20, notes: "First entry"),
        checkIn(0x27, tue6Oct, "okay", 45, notes: "removed", deleted: d("2026-10-06T22:00:00Z")),
        checkIn(0x28, d("2026-09-30T23:00:00Z"), "okay", 40, notes: "Added a few days later", createdAt: d("2026-10-03T09:00:00Z")),
    ],
    checkInSymptoms: [
        link(0x30, 0x20, 0x10, 3),
        link(0x31, 0x20, 0x11, 2),
        link(0x32, 0x21, 0x15, 1),
        link(0x33, 0x22, 0x13, 2),
        link(0x34, 0x23, 0x14, 1),                                     // to the hidden built-in
        link(0x35, 0x24, 0x16, 2),                                     // to the archived custom symptom
        link(0x36, 0x26, 0x12, 3),
        link(0x37, 0x25, 0x10, 1, deleted: d("2026-10-07T01:00:00Z")), // removed from a live entry
        link(0x38, 0x27, 0x11, 2, deleted: d("2026-10-06T22:00:00Z")), // tombstoned with its check-in
    ],
    cycleEntries: [
        cycle(0x40, sat3Oct, "periodStart", "medium"),
        cycle(0x41, mon5Oct, "flow", "heavy"),
        cycle(0x42, tue6Oct, "flow", "light"),
        cycle(0x43, earlyWed, "flow", "spotting"),
        cycle(0x44, d("2026-10-07T13:00:00Z"), "periodEnd", nil),
        cycle(0x45, longAgo, "flow", "unspecified"),
        cycle(0x46, d("2026-09-20T14:00:00Z"), "flow", "medium", deleted: d("2026-09-21T00:00:00Z")),
    ],
    medications: [
        // Two doses a day, tracked, auto-logged. Saved on 20 Oct, so the first dose time is 8 am that day.
        MedicationDTO(id: u(0x50), name: "Estradiol gel", dosage: "2 pumps", timing: "8:00 am", methodRaw: "gel", isActive: true,
                      doseAmount: 2, doseUnitRaw: "pumps", timeOfDayRaw: nil, kindRaw: "treatment", catalogGroupID: "oestrogen",
                      scheduleKindRaw: "weekly", weekdaysMask: 127, cycleLength: 28, cyclePauseDays: 7, cycleAnchor: nil,
                      doseTime: d("2026-10-19T21:00:00Z"), doseTimesJSON: gelTimes, frequencyRaw: nil, date: created, startDate: nil,
                      doseChangedAt: d("2026-06-01T02:30:00Z"), note: "Dose went up in June",
                      isOffLabel: false, isCompounded: false, isTracked: true, autoLogDoses: true, stoppedAt: nil,
                      ownerID: owner, createdAt: created, updatedAt: edited, deletedAt: nil, syncStatusRaw: "pendingUpload"),
        // Twice a week (Monday and Thursday), added on 1 Jul.
        MedicationDTO(id: u(0x51), name: "Estradiol patch", dosage: "50 mcg", timing: "9:00 am", methodRaw: "patch", isActive: true,
                      doseAmount: 50, doseUnitRaw: "mcg", timeOfDayRaw: nil, kindRaw: "treatment", catalogGroupID: "oestrogen",
                      scheduleKindRaw: "weekly", weekdaysMask: 0b0010010, cycleLength: 28, cyclePauseDays: 7, cycleAnchor: nil,
                      doseTime: d("2026-06-30T23:00:00Z"), doseTimesJSON: patchTimes, frequencyRaw: nil,
                      date: d("2026-07-01T00:30:00Z"), startDate: nil, doseChangedAt: nil, note: nil, isOffLabel: false,
                      isCompounded: false, isTracked: true, autoLogDoses: false, stoppedAt: nil,
                      ownerID: owner, createdAt: d("2026-07-01T00:30:00Z"), updatedAt: d("2026-07-01T00:30:00Z"),
                      deletedAt: nil, syncStatusRaw: "pendingUpload"),
        // A cycle with a pause from 1 Sep (a Sydney midnight), off-label, no dose time.
        MedicationDTO(id: u(0x52), name: "Progesterone", dosage: "100 mg", timing: "", methodRaw: "capsule", isActive: true,
                      doseAmount: 100, doseUnitRaw: "mg", timeOfDayRaw: nil, kindRaw: "treatment", catalogGroupID: "progesterone",
                      scheduleKindRaw: "cycle", weekdaysMask: 127, cycleLength: 28, cyclePauseDays: 14,
                      cycleAnchor: d("2026-08-31T14:00:00Z"), doseTime: nil,
                      doseTimesJSON: untimed("4B5C6D7E-8F90-4A1B-8C2D-3E4F5A6B7C8D"), frequencyRaw: nil, date: created,
                      startDate: nil, doseChangedAt: nil, note: nil, isOffLabel: true, isCompounded: false,
                      isTracked: true, autoLogDoses: false, stoppedAt: nil,
                      ownerID: owner, createdAt: created, updatedAt: created, deletedAt: nil, syncStatusRaw: "pendingUpload"),
        // As directed, typed in herself, compounded, not tracked on Home.
        MedicationDTO(id: u(0x53), name: "Testosterone cream", dosage: "0.5 ml", timing: "", methodRaw: "cream", isActive: true,
                      doseAmount: 0.5, doseUnitRaw: "ml", timeOfDayRaw: nil, kindRaw: "treatment", catalogGroupID: nil,
                      scheduleKindRaw: "asNeeded", weekdaysMask: 127, cycleLength: 28, cyclePauseDays: 7, cycleAnchor: nil,
                      doseTime: nil, doseTimesJSON: untimed("5C6D7E8F-9A0B-4C1D-8E2F-3A4B5C6D7E8F"), frequencyRaw: nil,
                      date: created, startDate: nil, doseChangedAt: nil, note: nil, isOffLabel: false, isCompounded: true,
                      isTracked: false, autoLogDoses: false, stoppedAt: nil,
                      ownerID: owner, createdAt: created, updatedAt: created, deletedAt: nil, syncStatusRaw: "pendingUpload"),
        // A supplement she stopped on the day she gave (a Sydney midnight).
        MedicationDTO(id: u(0x54), name: "Magnesium glycinate", dosage: "400 mg", timing: "", methodRaw: "capsule", isActive: false,
                      doseAmount: 400, doseUnitRaw: "mg", timeOfDayRaw: nil, kindRaw: "supplement", catalogGroupID: "supplements-common",
                      scheduleKindRaw: "weekly", weekdaysMask: 127, cycleLength: 28, cyclePauseDays: 7, cycleAnchor: nil,
                      doseTime: nil, doseTimesJSON: untimed("6D7E8F90-A1B2-4C3D-8E4F-5A6B7C8D9E0F"), frequencyRaw: nil,
                      date: d("2025-05-01T04:20:00Z"), startDate: nil, doseChangedAt: nil, note: "Upset my stomach",
                      isOffLabel: false, isCompounded: false, isTracked: false, autoLogDoses: false,
                      stoppedAt: d("2026-08-13T14:00:00Z"),
                      ownerID: owner, createdAt: created, updatedAt: edited, deletedAt: nil, syncStatusRaw: "pendingUpload"),
        // One she deleted: inactive and tombstoned, its doses left as they were.
        MedicationDTO(id: u(0x55), name: "Vitamin D", dosage: "1000 IU", timing: "", methodRaw: nil, isActive: false,
                      doseAmount: 1000, doseUnitRaw: "iu", timeOfDayRaw: nil, kindRaw: "supplement", catalogGroupID: "supplements-common",
                      scheduleKindRaw: "weekly", weekdaysMask: 127, cycleLength: 28, cyclePauseDays: 7, cycleAnchor: nil,
                      doseTime: nil, doseTimesJSON: untimed("7E8F90A1-B2C3-4D4E-8F5A-6B7C8D9E0F1A"), frequencyRaw: nil,
                      date: created, startDate: nil, doseChangedAt: nil, note: nil,
                      isOffLabel: false, isCompounded: false, isTracked: true, autoLogDoses: false, stoppedAt: nil,
                      ownerID: owner, createdAt: created, updatedAt: d("2026-10-01T00:00:00Z"), deletedAt: d("2026-10-01T00:00:00Z"),
                      syncStatusRaw: "pendingUpload"),
    ],
    medicationLogs: [
        dose(0x60, sat3Oct, 0x50, slot: gelMorning),
        dose(0x61, sat3Oct, 0x50, slot: gelEvening, deleted: d("2026-10-03T10:00:00Z")),  // ticked, then unticked
        dose(0x62, mon5Oct, 0x50, slot: gelMorning),
        dose(0x63, mon5Oct, 0x51, slot: patchSlot),
        dose(0x64, tue6Oct, 0x52, slot: nil),
        dose(0x65, d("2026-08-12T14:00:00Z"), 0x54, slot: nil),
        dose(0x66, tue6Oct, 0x50, slot: gelMorning, deleted: d("2026-10-06T23:00:00Z")),
        dose(0x68, d("2026-09-27T14:00:00Z"), 0x55, slot: nil),       // a live dose of the deleted medicine
    ],
    insights: [InsightDTO(id: u(0x70), title: "Cycle length", detail: "Your last three cycles ran 26 to 31 days.",
                          timeframe: "Last 3 cycles", iconKey: "arrow.left.and.right", accentRaw: "sage",
                          generatedAt: edited, ownerID: owner, createdAt: edited, updatedAt: edited, deletedAt: nil,
                          syncStatusRaw: "pendingUpload")],
    activityLogs: [
        activity(0x80, sat3Oct, "steps", 6234),
        activity(0x81, sat3Oct, "water", 6),
        activity(0x82, sat3Oct, "sleep", 6.5),                         // the check-in's sleep
        activity(0x83, mon5Oct, "eat.protein", 1),                     // eating: yes
        activity(0x84, mon5Oct, "eat.veg", 0),                         // eating: an explicit no
        activity(0x85, tue6Oct, "meditation", 1),
        activity(0x86, tue6Oct, "exercise", 2, deleted: d("2026-10-06T21:00:00Z")),
    ],
    chatMessages: [],
    dailySummaries: [],
    healthSamples: [
        reading(0x90, "restingHeartRate", sat3Oct, 58, "bpm"),
        reading(0x91, "restingHeartRate", mon5Oct, 61, "bpm"),
        reading(0x92, "hrv", mon5Oct, 42.25, "ms"),
    ]
)

let encoder = JSONEncoder()
encoder.dateEncodingStrategy = .iso8601
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]   // as iOS BackupService.encode
let data = try encoder.encode(backup)
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("wrote \(data.count) bytes")
