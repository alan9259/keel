import Foundation
import SwiftData

/// The server tables (supabase/migrations), as `SyncTables` describes them.
enum RecordType {
    static let profile = "profiles"
    static let checkIn = "check_ins"
    static let symptom = "symptoms"
    static let symptomChoice = "symptom_choices"
    static let checkInSymptom = "check_in_symptoms"
    static let cycleEntry = "cycle_entries"
    static let medication = "medications"
    static let medicationLog = "medication_logs"
    static let activityLog = "activity_logs"
    static let healthSample = "health_samples"
    static let healthActivitySample = "health_activity_samples"
    static let healthFlowSample = "health_flow_samples"
    // Insights are worked out on each phone, and chat messages and daily reflections (generated
    // text from earlier builds) are no longer kept: none of them sync (plan §3).
}

// MARK: - Encoding (model → RemoteRecord)

/// One of her records that syncs: it gives its table's own columns by their server names. The
/// envelope (id, owner, times, tombstone) is added by `makeRemoteRecord`, and `SyncWire` sends
/// every column of the table, null where the record has nothing.
protocol RemoteMappable: Syncable {
    static var recordType: String { get }
    func remoteFields() -> [String: RemoteValue]
}

func makeRemoteRecord<T: RemoteMappable>(_ model: T) -> RemoteRecord {
    RemoteRecord(
        recordType: T.recordType,
        id: model.id,
        ownerID: model.ownerID,
        createdAt: model.createdAt,
        updatedAt: model.updatedAt,
        deletedAt: model.deletedAt,
        fields: model.remoteFields()
    )
}

extension RemoteMappable {
    func toRemoteRecord() -> RemoteRecord { makeRemoteRecord(self) }
}

/// Leaves out a column with no value.
private func put(_ fields: inout [String: RemoteValue], _ column: String, _ value: RemoteValue?) {
    if let value { fields[column] = value }
}

extension UserProfile: RemoteMappable {
    static var recordType: String { RecordType.profile }
    /// Her profile only. This phone's Health connection, onboarding and details are `DeviceState`
    /// or not stored (plan R5), and her old Apple sign-in id isn't kept on the server: her account
    /// knows how she signs in (P2).
    func remoteFields() -> [String: RemoteValue] {
        var f: [String: RemoteValue] = [
            "first_name": .string(firstName),
            "tracking_start_date": .date(trackingStartDate),
        ]
        put(&f, "last_name", lastName.map(RemoteValue.string))
        put(&f, "birth_year", birthYear.map(RemoteValue.int))
        put(&f, "mobile", mobile.map(RemoteValue.string))
        put(&f, "email", email.map(RemoteValue.string))
        put(&f, "periods_not_applicable_reason", periodsNotApplicableReason.map(RemoteValue.string))
        put(&f, "hysterectomy_raw", hysterectomyRaw.map(RemoteValue.string))
        put(&f, "hysterectomy_year", hysterectomyYear.map(RemoteValue.int))
        put(&f, "pathway_raw", pathwayRaw.map(RemoteValue.string))
        put(&f, "region", region.map(RemoteValue.string))
        return f
    }
}

extension CheckIn: RemoteMappable {
    static var recordType: String { RecordType.checkIn }
    func remoteFields() -> [String: RemoteValue] {
        var f: [String: RemoteValue] = ["date": .date(date), "mood_raw": .string(moodRaw), "energy": .int(energy)]
        put(&f, "notes", notes.map(RemoteValue.string))
        put(&f, "alcohol_count", alcoholCount.map(RemoteValue.int))
        return f
    }
}

extension Symptom: RemoteMappable {
    static var recordType: String { RecordType.symptom }
    func remoteFields() -> [String: RemoteValue] {
        ["name": .string(name), "category_raw": .string(categoryRaw), "is_custom": .bool(isCustom),
         "is_archived": .bool(isArchived), "is_default_chip": .bool(isDefaultChip)]
    }
}

extension SymptomChoice: RemoteMappable {
    static var recordType: String { RecordType.symptomChoice }
    func remoteFields() -> [String: RemoteValue] {
        var f: [String: RemoteValue] = ["is_hidden": .bool(isHidden)]
        put(&f, "category_raw", categoryRaw.map(RemoteValue.string))
        return f
    }
}

extension CheckInSymptom: RemoteMappable {
    static var recordType: String { RecordType.checkInSymptom }
    func remoteFields() -> [String: RemoteValue] {
        var f: [String: RemoteValue] = ["severity": .int(severity), "source_raw": .string(sourceRaw)]
        put(&f, "check_in_id", checkInID.map(RemoteValue.uuid))
        put(&f, "symptom_id", symptomID.map(RemoteValue.uuid))
        return f
    }
}

extension CycleEntry: RemoteMappable {
    static var recordType: String { RecordType.cycleEntry }
    func remoteFields() -> [String: RemoteValue] {
        var f: [String: RemoteValue] = ["date": .date(date), "day": .string(day), "type_raw": .string(typeRaw),
                                        "source_raw": .string(sourceRaw)]
        put(&f, "flow_level_raw", flowLevelRaw.map(RemoteValue.string))
        return f
    }
}

extension Medication: RemoteMappable {
    static var recordType: String { RecordType.medication }
    func remoteFields() -> [String: RemoteValue] {
        var f: [String: RemoteValue] = [
            "name": .string(name),
            "dosage": .string(dosage),
            "timing": .string(timing),
            "is_active": .bool(isActive),
            "is_tracked": .bool(isTracked),
            "auto_log_doses": .bool(autoLogDoses),
            "weekdays_mask": .int(weekdaysMask),
            "cycle_length": .int(cycleLength),
            "cycle_pause_days": .int(cyclePauseDays),
            "kind_raw": .string(kindRaw),
            "is_off_label": .bool(isOffLabel),
            "is_compounded": .bool(isCompounded),
        ]
        put(&f, "dose_amount", doseAmount.map(RemoteValue.double))
        put(&f, "dose_unit_raw", doseUnitRaw.map(RemoteValue.string))
        put(&f, "method_raw", methodRaw.map(RemoteValue.string))
        put(&f, "schedule_kind_raw", scheduleKindRaw.map(RemoteValue.string))
        put(&f, "cycle_anchor", cycleAnchor.map(RemoteValue.date))
        put(&f, "dose_times_json", doseTimesJSON.map(RemoteValue.string))
        put(&f, "dose_time", doseTime.map(RemoteValue.date))
        put(&f, "catalog_group_id", catalogGroupID.map(RemoteValue.string))
        put(&f, "frequency_raw", frequencyRaw.map(RemoteValue.string))
        put(&f, "time_of_day_raw", timeOfDayRaw.map(RemoteValue.string))
        put(&f, "date", date.map(RemoteValue.date))
        put(&f, "dose_changed_at", doseChangedAt.map(RemoteValue.date))
        put(&f, "stopped_at", stoppedAt.map(RemoteValue.date))
        put(&f, "note", note.map(RemoteValue.string))
        return f
    }
}

extension MedicationLog: RemoteMappable {
    static var recordType: String { RecordType.medicationLog }
    func remoteFields() -> [String: RemoteValue] {
        var f: [String: RemoteValue] = ["date": .date(date), "day": .string(day), "taken": .bool(taken)]
        put(&f, "slot", slot.map(RemoteValue.string))
        put(&f, "medication_id", medicationID.map(RemoteValue.uuid))
        return f
    }
}

extension ActivityLog: RemoteMappable {
    static var recordType: String { RecordType.activityLog }
    func remoteFields() -> [String: RemoteValue] {
        ["date": .date(date), "day": .string(day), "activity_id": .string(activityID), "amount": .double(amount),
         "source_raw": .string(sourceRaw)]
    }
}

// MARK: - Decoding (RemoteRecord → model upsert)

/// Applies pulled rows to the store: find or make each row by id, link it to the rows it points
/// at, and keep whichever copy changed last (last write wins on `updatedAt`, to the millisecond,
/// as the server decides it; at the same time the server's copy goes in). A pulled tombstone marks her copy deleted and leaves its fields as
/// they were; the server's copy is empty (plan §10).
@MainActor
struct RemoteApplier {
    let context: ModelContext
    var mode: Mode = .pull()

    enum Mode: Equatable {
        /// Rows from the server: they're synced once applied, and at the same time the server's
        /// copy goes in. They're owned by `account` (the engine's, lower case, as the server writes
        /// it), or by the row's owner when none is given.
        case pull(account: String? = nil)
        /// Rows from a backup restored while she syncs (D11, S15; newest wins, owner 31 Dec 2026):
        /// only a newer row changes hers, and what changes is hers to upload, under her account.
        case restore(account: String)
    }

    struct Outcome: Equatable {
        /// Rows that changed this phone's store.
        var applied = 0
        /// Rows whose link (a check-in, symptom or medicine) isn't on this phone: applied without
        /// it, and logged. The engines send a pass's rows from one snapshot in upload order and pull
        /// parents after children, so a link's check-in or medicine is always there; a symptom may
        /// not be (a built-in from a newer catalog).
        var unlinked = 0
        /// A medicine or a dose changed, so reminders need scheduling again (S18).
        var medicinesChanged = false
        /// Medicines deleted or stopped on another phone: their reminders go here too (S6).
        var endedMedicines: Set<UUID> = []
    }

    /// Applies in upload order, so a link's check-in, symptom or medicine is there first. Saves.
    @discardableResult
    func apply(_ records: [RemoteRecord]) -> Outcome {
        let order = SyncTables.entries.map(\.name)
        var outcome = Outcome()
        let sorted = records.enumerated().sorted { a, b in
            let x = order.firstIndex(of: a.element.recordType) ?? order.count
            let y = order.firstIndex(of: b.element.recordType) ?? order.count
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
        for record in sorted { apply(record, &outcome) }
        try? context.save()
        return outcome
    }

    private func apply(_ r: RemoteRecord, _ outcome: inout Outcome) {
        let changed: Bool
        switch r.recordType {
        case RecordType.profile: changed = applyProfile(r)
        case RecordType.checkIn: changed = applyCheckIn(r)
        case RecordType.symptom: changed = applySymptom(r)
        case RecordType.symptomChoice: changed = applySymptomChoice(r)
        case RecordType.checkInSymptom: changed = applyCheckInSymptom(r, &outcome)
        case RecordType.cycleEntry: changed = applyCycleEntry(r)
        case RecordType.medication: changed = applyMedication(r)
        case RecordType.medicationLog: changed = applyMedicationLog(r, &outcome)
        case RecordType.activityLog: changed = applyActivityLog(r)
        default: changed = false
        }
        guard changed else { return }
        outcome.applied += 1
        if r.recordType == RecordType.medication || r.recordType == RecordType.medicationLog {
            outcome.medicinesChanged = true
        }
        if r.recordType == RecordType.medication, r.deletedAt != nil || r.fields["is_active"]?.asBool == false {
            outcome.endedMedicines.insert(r.id)
        }
    }

    /// Finds the row by id or makes it, unless her copy is newer: the server's rule, so the phone
    /// keeps what the server keeps (the same time is the server's copy). `fill` writes every
    /// column from the record, absent ones as nil or their default; it doesn't run for a tombstone
    /// over a copy she has, which keeps her fields. Returns whether the store changed.
    private func upsert<T: PersistentModel & Syncable>(
        _ r: RemoteRecord, _ type: T.Type, make: () -> T, fill: (T) -> Void
    ) -> Bool {
        let id = r.id
        let existing = (try? context.fetch(FetchDescriptor<T>(predicate: #Predicate { $0.id == id })))?.first
        if let existing {
            let incoming = SyncTime.milliseconds(r.updatedAt), hers = SyncTime.milliseconds(existing.updatedAt)
            switch mode {
            case .pull: if incoming < hers { return false }
            case .restore: if incoming <= hers { return false }
            }
        }
        let model = existing ?? make()
        if existing == nil { context.insert(model) }
        if existing == nil || r.deletedAt == nil { fill(model) }
        model.createdAt = r.createdAt
        model.updatedAt = r.updatedAt
        model.deletedAt = r.deletedAt
        switch mode {
        case .pull(let account):
            model.ownerID = account ?? r.ownerID
            model.syncStatus = .synced
        case .restore(let account):
            model.ownerID = account
            model.syncStatus = .pendingUpload
        }
        return true
    }

    private func applyProfile(_ r: RemoteRecord) -> Bool {
        upsert(r, UserProfile.self, make: { UserProfile(id: r.id, firstName: "", ownerID: r.ownerID) }) { p in
            let f = r.fields
            p.firstName = f["first_name"]?.asString ?? ""
            p.lastName = f["last_name"]?.asString
            p.birthYear = f["birth_year"]?.asInt
            p.mobile = f["mobile"]?.asString
            p.email = f["email"]?.asString
            p.periodsNotApplicableReason = f["periods_not_applicable_reason"]?.asString
            p.hysterectomyRaw = f["hysterectomy_raw"]?.asString
            p.hysterectomyYear = f["hysterectomy_year"]?.asInt
            p.pathwayRaw = f["pathway_raw"]?.asString
            p.region = f["region"]?.asString
            p.trackingStartDate = f["tracking_start_date"]?.asDate ?? r.createdAt
        }
    }

    private func applyCheckIn(_ r: RemoteRecord) -> Bool {
        upsert(r, CheckIn.self, make: { CheckIn(id: r.id, mood: .okay, energy: CheckIn.energyNotRecorded, ownerID: r.ownerID) }) { c in
            let f = r.fields
            c.date = f["date"]?.asDate ?? r.createdAt
            // Kept as sent, so a mood a newer app added survives her editing it here.
            c.moodRaw = f["mood_raw"]?.asString ?? Mood.okay.rawValue
            c.energy = f["energy"]?.asInt ?? CheckIn.energyNotRecorded
            c.notes = f["notes"]?.asString
            c.alcoholCount = f["alcohol_count"]?.asInt
        }
    }

    private func applySymptom(_ r: RemoteRecord) -> Bool {
        upsert(r, Symptom.self, make: { Symptom(id: r.id, name: "", category: .body, isCustom: true, ownerID: r.ownerID) }) { s in
            let f = r.fields
            s.name = f["name"]?.asString ?? ""
            // Kept as sent, so a group she made survives the round trip.
            s.categoryRaw = f["category_raw"]?.asString ?? SymptomCategory.body.rawValue
            s.isCustom = f["is_custom"]?.asBool ?? true
            s.isArchived = f["is_archived"]?.asBool ?? false
            s.isDefaultChip = f["is_default_chip"]?.asBool ?? false
        }
    }

    /// Her choice for a built-in, and the built-in's row, which shows it (`SymptomRepository`).
    private func applySymptomChoice(_ r: RemoteRecord) -> Bool {
        let changed = upsert(r, SymptomChoice.self, make: { SymptomChoice(symptomID: r.id, ownerID: r.ownerID) }) { c in
            c.categoryRaw = r.fields["category_raw"]?.asString
            c.isHidden = r.fields["is_hidden"]?.asBool ?? false
        }
        guard changed else { return false }
        let id = r.id
        guard let choice = (try? context.fetch(FetchDescriptor<SymptomChoice>(predicate: #Predicate { $0.id == id })))?.first,
              let builtIn = (try? context.fetch(FetchDescriptor<Symptom>(predicate: #Predicate { $0.id == id })))?.first,
              !builtIn.isCustom else { return true }
        let catalogGroup = SymptomCatalog.entry(named: builtIn.name)?.category.rawValue ?? builtIn.categoryRaw
        let active = choice.deletedAt == nil
        builtIn.categoryRaw = (active ? choice.categoryRaw : nil) ?? catalogGroup
        builtIn.isArchived = active && choice.isHidden
        // Reference data: nothing of it uploads (`SymptomRepository.markReferenceData`).
        builtIn.updatedAt = .now
        builtIn.syncStatus = .synced
        return true
    }

    private func applyCheckInSymptom(_ r: RemoteRecord, _ outcome: inout Outcome) -> Bool {
        let checkInID = r.fields["check_in_id"]?.asUUID
        let symptomID = r.fields["symptom_id"]?.asUUID
        let checkIn = checkInID.flatMap { cid in
            (try? context.fetch(FetchDescriptor<CheckIn>(predicate: #Predicate { $0.id == cid })))?.first
        }
        let symptom = symptomID.flatMap { sid in
            (try? context.fetch(FetchDescriptor<Symptom>(predicate: #Predicate { $0.id == sid })))?.first
        }
        let changed = upsert(r, CheckInSymptom.self, make: { CheckInSymptom(id: r.id, checkIn: nil, symptom: nil, ownerID: r.ownerID) }) { link in
            link.checkIn = checkIn
            link.symptom = symptom
            link.severity = r.fields["severity"]?.asInt ?? 1
            link.sourceRaw = r.fields["source_raw"]?.asString ?? DataSource.manual.rawValue
        }
        if changed, r.deletedAt == nil, (checkInID != nil && checkIn == nil) || (symptomID != nil && symptom == nil) {
            outcome.unlinked += 1
        }
        return changed
    }

    /// A dose's, activity's or period day's day and date (plan P1e): its day, starting where that
    /// day starts on this phone. Without one, the day worked out from its date as for a record an
    /// earlier build wrote.
    private func dayAndDate(_ r: RemoteRecord) -> (day: String, date: Date) {
        if let day = r.fields["day"]?.asString, let start = EntryDays.start(of: day) { return (day, start) }
        let date = r.fields["date"]?.asDate ?? r.createdAt
        let day = EntryDays.dayOfEarlierRecord(date)
        return (day, EntryDays.start(of: day) ?? date)
    }

    private func applyCycleEntry(_ r: RemoteRecord) -> Bool {
        upsert(r, CycleEntry.self, make: { CycleEntry(id: r.id, date: r.createdAt, type: .flow, ownerID: r.ownerID) }) { e in
            let (day, date) = dayAndDate(r)
            e.day = day
            e.date = date
            e.typeRaw = r.fields["type_raw"]?.asString ?? CycleEntryType.flow.rawValue
            e.flowLevelRaw = r.fields["flow_level_raw"]?.asString
            e.sourceRaw = r.fields["source_raw"]?.asString ?? DataSource.manual.rawValue
        }
    }

    private func applyMedication(_ r: RemoteRecord) -> Bool {
        upsert(r, Medication.self, make: { Medication(id: r.id, name: "", dosage: "", timing: "", ownerID: r.ownerID) }) { m in
            let f = r.fields
            m.name = f["name"]?.asString ?? ""
            m.dosage = f["dosage"]?.asString ?? ""
            m.doseAmount = f["dose_amount"]?.asDouble
            m.doseUnitRaw = f["dose_unit_raw"]?.asString
            m.timing = f["timing"]?.asString ?? ""
            m.methodRaw = f["method_raw"]?.asString
            m.isActive = f["is_active"]?.asBool ?? true
            m.isTracked = f["is_tracked"]?.asBool ?? true
            m.autoLogDoses = f["auto_log_doses"]?.asBool ?? false
            m.scheduleKindRaw = f["schedule_kind_raw"]?.asString
            m.weekdaysMask = f["weekdays_mask"]?.asInt ?? 0
            m.cycleLength = f["cycle_length"]?.asInt ?? 28
            m.cyclePauseDays = f["cycle_pause_days"]?.asInt ?? 7
            m.cycleAnchor = f["cycle_anchor"]?.asDate
            m.doseTimesJSON = f["dose_times_json"]?.asString
            m.doseTime = f["dose_time"]?.asDate
            m.kindRaw = f["kind_raw"]?.asString ?? TreatmentKind.supplement.rawValue
            m.catalogGroupID = f["catalog_group_id"]?.asString
            m.frequencyRaw = f["frequency_raw"]?.asString
            m.timeOfDayRaw = f["time_of_day_raw"]?.asString
            m.date = f["date"]?.asDate
            m.doseChangedAt = f["dose_changed_at"]?.asDate
            m.stoppedAt = f["stopped_at"]?.asDate
            m.note = f["note"]?.asString
            m.isOffLabel = f["is_off_label"]?.asBool ?? false
            m.isCompounded = f["is_compounded"]?.asBool ?? false
        }
    }

    private func applyMedicationLog(_ r: RemoteRecord, _ outcome: inout Outcome) -> Bool {
        let medicationID = r.fields["medication_id"]?.asUUID
        let medication = medicationID.flatMap { mid in
            (try? context.fetch(FetchDescriptor<Medication>(predicate: #Predicate { $0.id == mid })))?.first
        }
        let changed = upsert(r, MedicationLog.self, make: { MedicationLog(id: r.id, date: r.createdAt, taken: false, medication: nil, ownerID: r.ownerID) }) { log in
            let (day, date) = dayAndDate(r)
            log.day = day
            log.date = date
            log.slot = r.fields["slot"]?.asString
            log.taken = r.fields["taken"]?.asBool ?? false
            log.medication = medication
        }
        if changed, r.deletedAt == nil, medicationID != nil, medication == nil { outcome.unlinked += 1 }
        return changed
    }

    private func applyActivityLog(_ r: RemoteRecord) -> Bool {
        upsert(r, ActivityLog.self, make: { ActivityLog(id: r.id, date: r.createdAt, activityID: "", amount: 0, ownerID: r.ownerID) }) { a in
            let (day, date) = dayAndDate(r)
            a.day = day
            a.date = date
            a.activityID = r.fields["activity_id"]?.asString ?? ""
            a.amount = r.fields["amount"]?.asDouble ?? 0
            a.sourceRaw = r.fields["source_raw"]?.asString ?? DataSource.manual.rawValue
        }
    }
}
