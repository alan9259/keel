import CryptoKit
import Foundation
import SwiftData

/// A name-based UUID (version 5, RFC 4122): SHA-1 of a namespace and a name, UTF-8. The same name
/// gives the same id on every phone, iOS or Android, which is what makes built-in symptoms (P1b)
/// and per-day records (P1c) one record across phones.
enum NameBasedUUID {
    static func make(namespace: UUID, name: String) -> UUID {
        let space = withUnsafeBytes(of: namespace.uuid) { Array($0) }
        var bytes = Array(Insecure.SHA1.hash(data: space + Array(name.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50   // version 5
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 4122 variant
        return bytes.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
    }

    /// True for a name-based id. Every other id Keel has written is random (version 4).
    static func isNameBased(_ id: UUID) -> Bool { id.uuid.6 >> 4 == 5 }
}

/// Ids for per-day records (docs/supabase-migration-plan.md, P1c, finding R4): a dose, an activity
/// and a period day each have one record per day, so their id comes from that key. Two phones
/// logging the same dose give it the same id, and sync makes it one record instead of two.
/// `fixtures/sync/natural-keys.json` lists sample keys and ids; both suites check them.
///
/// Her profile gets a fixed id the same way (`profileID`, P1d, R12), so she has one per account.
///
/// Her account isn't in the key, so signing in never changes an id (the server keys rows by owner
/// and id). The day is the record's `day`: the date she logged it for, which never changes (P1e,
/// `EntryDays`).
enum NaturalKeys {
    static let namespace = UUID(uuidString: "D61EF20F-ABEB-4418-B95E-5ED08F056462")!

    /// The day `date` falls on in `calendar`'s time zone, as yyyy-MM-dd in the Gregorian calendar
    /// whatever calendar the phone shows (a Buddhist or Japanese year would give another id than
    /// Android's for the same day). `fixtures/sync/days.json` lists cases both suites check.
    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let c = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// A dose: the medicine, the day, and the dose slot (nil for a whole-day tick).
    static func medicationLogID(medicationID: UUID, day: String, slot: String?) -> UUID {
        NameBasedUUID.make(namespace: namespace, name: "medication-log|\(medicationID.uuidString)|\(day)|\(slot ?? "")")
    }

    static func activityLogID(activityID: String, day: String) -> UUID {
        NameBasedUUID.make(namespace: namespace, name: "activity-log|\(activityID)|\(day)")
    }

    static func cycleEntryID(typeRaw: String, day: String) -> UUID {
        NameBasedUUID.make(namespace: namespace, name: "cycle-entry|\(typeRaw)|\(day)")
    }

    /// Her profile (plan R12, P1d): one per account, so its key has nothing in it. Every phone
    /// gives it this id, and sync makes the profiles of all her phones one record.
    static let profileID = NameBasedUUID.make(namespace: namespace, name: "user-profile")

    /// Apple Health imports (plan §10, P3a): one per measure, day and platform, so two iPhones
    /// share one row on the server and an iPhone and an Android phone keep one each.
    static let applePlatform = "appleHealth"

    static func healthSampleID(typeID: String, day: String, platform: String = applePlatform) -> UUID {
        NameBasedUUID.make(namespace: namespace, name: "health-sample|\(typeID)|\(day)|\(platform)")
    }

    static func healthActivitySampleID(activityID: String, day: String, platform: String = applePlatform) -> UUID {
        NameBasedUUID.make(namespace: namespace, name: "health-activity|\(activityID)|\(day)|\(platform)")
    }

    static func healthFlowSampleID(day: String, platform: String = applePlatform) -> UUID {
        NameBasedUUID.make(namespace: namespace, name: "health-flow|\(day)|\(platform)")
    }
}

extension NaturalKeys {
    /// Gives every per-day record its key's id, and makes the records that share a key one.
    /// Builds up to 1.0.1 gave each a random id, so a store or backup from them can hold two for
    /// one key: two phones (or auto-log on both) logging one dose, or a check-in and the Activities
    /// screen saving one night's sleep (R4, R10).
    ///
    /// A record already on a name-based id keeps it: ids never change once made, so this runs at
    /// every launch and after a restore and changes nothing the second time. Run it after
    /// `EntryDays.keepOnTheirDays`, so every record has its day. A dose whose medicine isn't there has no key
    /// and is left as it is. Which record of a key is kept: `keptFirst`. The others go (nothing
    /// has uploaded them). Neither `updatedAt` nor the sync status changes, as with built-in ids:
    /// the first sync uploads every row anyway (R14). Returns whether anything changed; the caller
    /// saves.
    @discardableResult
    nonisolated static func giveRecordsTheirIDs(in context: ModelContext, calendar: Calendar = .current) throws -> Bool {
        let doses = merge(try context.fetch(FetchDescriptor<MedicationLog>()), in: context, key: { log in
            log.medication.map { medicationLogID(medicationID: $0.id, day: day(log.day, log.date, calendar), slot: log.slot) }
        }, setID: { $0.id = $1 })
        let activities = merge(try context.fetch(FetchDescriptor<ActivityLog>()), in: context, key: {
            activityLogID(activityID: $0.activityID, day: day($0.day, $0.date, calendar))
        }, setID: { $0.id = $1 })
        let cycle = merge(try context.fetch(FetchDescriptor<CycleEntry>()), in: context, key: {
            cycleEntryID(typeRaw: $0.typeRaw, day: day($0.day, $0.date, calendar))
        }, setID: { $0.id = $1 })
        let profile = giveProfileItsID(try context.fetch(FetchDescriptor<UserProfile>()), in: context)
        return doses || activities || cycle || profile
    }

    /// A record's day: its own, or for one an earlier build wrote (none yet, or not a date), the
    /// day it was logged for (`EntryDays.dayOfEarlierRecord`).
    private nonisolated static func day(_ day: String, _ date: Date, _ calendar: Calendar) -> String {
        EntryDays.start(of: day, calendar: calendar) == nil ? EntryDays.dayOfEarlierRecord(date, calendar: calendar) : day
    }

    /// Her profile goes on `profileID` (plan R12, P1d). Builds up to 1.0.1 gave it a random id,
    /// and a backup can hold several. The one kept is the one the app shows
    /// (`UserRepository.currentProfile`), so nothing she sees changes: `profileKeptFirst`. The
    /// others go, with `updatedAt` and the sync status unchanged, as for the records above.
    private nonisolated static func giveProfileItsID(_ profiles: [UserProfile], in context: ModelContext) -> Bool {
        let ordered = profiles.sorted {
            profileKeptFirst((live: $0.deletedAt == nil, createdAt: $0.createdAt, onID: $0.id == profileID, id: $0.id),
                             (live: $1.deletedAt == nil, createdAt: $1.createdAt, onID: $1.id == profileID, id: $1.id))
        }
        guard let kept = ordered.first else { return false }
        var changed = false
        for other in ordered.dropFirst() {
            context.delete(other)
            changed = true
        }
        if kept.id != profileID {
            kept.id = profileID
            changed = true
        }
        return changed
    }

    typealias ProfileCandidate = (live: Bool, createdAt: Date, onID: Bool, id: UUID)

    /// Which of two profiles is kept: a live one over a removed one, then the older (the app shows
    /// the oldest live profile), then the one already on `profileID`, then a fixed order.
    nonisolated static func profileKeptFirst(_ a: ProfileCandidate, _ b: ProfileCandidate) -> Bool {
        if a.live != b.live { return a.live }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        if a.onID != b.onID { return a.onID }
        return a.id.uuidString < b.id.uuidString
    }

    private nonisolated static func merge<T: PersistentModel & Syncable>(
        _ rows: [T], in context: ModelContext, key: (T) -> UUID?, setID: (T, UUID) -> Void
    ) -> Bool {
        var groups: [UUID: [T]] = [:]
        for row in rows {
            guard let id = NameBasedUUID.isNameBased(row.id) ? row.id : key(row) else { continue }
            groups[id, default: []].append(row)
        }
        var changed = false
        for (id, group) in groups {
            let ordered = group.sorted {
                keptFirst((live: $0.deletedAt == nil, updatedAt: $0.updatedAt, onID: $0.id == id, id: $0.id),
                          (live: $1.deletedAt == nil, updatedAt: $1.updatedAt, onID: $1.id == id, id: $1.id))
            }
            for other in ordered.dropFirst() {
                context.delete(other)
                changed = true
            }
            if ordered[0].id != id {
                setID(ordered[0], id)
                changed = true
            }
        }
        return changed
    }

    typealias Candidate = (live: Bool, updatedAt: Date, onID: Bool, id: UUID)

    /// Which of two records sharing a key is kept: a live one over a removed one (the screens show
    /// the live one, so what she sees doesn't change), then the one changed last, then the one
    /// already on the key's id, then a fixed order.
    nonisolated static func keptFirst(_ a: Candidate, _ b: Candidate) -> Bool {
        if a.live != b.live { return a.live }
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
        if a.onID != b.onID { return a.onID }
        return a.id.uuidString < b.id.uuidString
    }

    // The record for a key, whatever its state, so a write brings it back rather than adding a
    // second record beside a removed one.

    static func medicationLog(_ id: UUID, in context: ModelContext) -> MedicationLog? {
        try? context.fetch(FetchDescriptor<MedicationLog>(predicate: #Predicate { $0.id == id })).first
    }

    static func activityLog(_ id: UUID, in context: ModelContext) -> ActivityLog? {
        try? context.fetch(FetchDescriptor<ActivityLog>(predicate: #Predicate { $0.id == id })).first
    }

    static func cycleEntry(_ id: UUID, in context: ModelContext) -> CycleEntry? {
        try? context.fetch(FetchDescriptor<CycleEntry>(predicate: #Predicate { $0.id == id })).first
    }
}
