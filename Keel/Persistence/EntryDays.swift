import Foundation
import SwiftData

/// Which day a dose, an activity or a period day is on (docs/supabase-migration-plan.md, P1e,
/// finding R6). Each keeps the day she logged it for, its `day` (yyyy-MM-dd), on every phone and in
/// every time zone: a Monday dose logged in Sydney is still Monday's after a flight to Perth, a
/// restore in Los Angeles, or a sync to a phone in London. Its id comes from that day too (P1c).
///
/// Its `date` is where that day starts on this phone, which is how every screen finds it. When the
/// phone's time zone changes, `keepOnTheirDays` moves each `date` to the start of its day in the
/// new zone, so nothing moves to another day and nothing is logged twice. A check-in is a moment,
/// not a day: it shows on the day it falls on where the phone is.
///
/// `fixtures/sync/days.json` lists moments in seven zones and the day each is on; iOS
/// `DayFixtureTests` and Android's check both apps against it.
enum EntryDays {
    /// Where `day` (yyyy-MM-dd, Gregorian) starts in `calendar`'s time zone: midnight, or the first
    /// moment after it where the clocks go forward at midnight. Nil if `day` isn't a date.
    nonisolated static func start(of day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let midday = gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              NaturalKeys.dayKey(midday, calendar: gregorian) == day else { return nil }
        return gregorian.startOfDay(for: midday)
    }

    /// The day a record an earlier build wrote (with no day of its own) is for. Every build stored
    /// it as the start of the day in the zone the phone was in then, so: the day it starts here, if
    /// it starts one here; otherwise the day it starts at the one UTC offset from -10:00 to +13:45
    /// where it's midnight (Hawaii to New Zealand's daylight saving, Tonga and Samoa: only a few
    /// small Pacific islands are outside it). So a dose logged in Sydney on 1.0.x is still that
    /// day's when the update first opens in Perth, or its backup is restored there. A date that's
    /// no offset's midnight takes the day it falls on here.
    nonisolated static func dayOfEarlierRecord(_ date: Date, calendar: Calendar = .current) -> String {
        let here = NaturalKeys.dayKey(date, calendar: calendar)
        if calendar.startOfDay(for: date) == date { return here }
        let t = date.timeIntervalSince1970
        guard t == t.rounded() else { return here }
        let seconds = Int(t)
        let day = 86_400
        var offset = (day - ((seconds % day) + day) % day) % day
        if offset > 49_500 { offset -= day }                     // past +13:45: the other side
        guard offset >= -36_000, offset % 900 == 0 else { return here }   // before -10:00, or not a zone's
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return NaturalKeys.dayKey(Date(timeIntervalSince1970: TimeInterval(seconds + offset)), calendar: utc)
    }

    /// Gives every record its day and puts its `date` at the start of that day here. A record an
    /// earlier build wrote has no day yet (nor does one whose day isn't a date): it gets the day it
    /// was logged for, from its date (`dayOfEarlierRecord`). Runs at launch, after a restore, and when the phone's time zone changes. Neither
    /// `updatedAt` nor the sync status changes: `date` is this phone's, and her day is unchanged.
    /// Returns whether anything changed; the caller saves.
    @discardableResult
    nonisolated static func keepOnTheirDays(in context: ModelContext, calendar: Calendar = .current) throws -> Bool {
        var changed = false
        // Only what differs is set: setting a value SwiftData already holds still counts as a change.
        func keep(day: String, date: Date, setDay: (String) -> Void, setDate: (Date) -> Void) {
            var day = day
            if day.isEmpty || start(of: day, calendar: calendar) == nil {
                day = dayOfEarlierRecord(date, calendar: calendar)
                setDay(day)
                changed = true
            }
            if let start = start(of: day, calendar: calendar), start != date {
                setDate(start)
                changed = true
            }
        }
        for log in try context.fetch(FetchDescriptor<MedicationLog>()) {
            keep(day: log.day, date: log.date, setDay: { log.day = $0 }, setDate: { log.date = $0 })
        }
        for log in try context.fetch(FetchDescriptor<ActivityLog>()) {
            keep(day: log.day, date: log.date, setDay: { log.day = $0 }, setDate: { log.date = $0 })
        }
        for entry in try context.fetch(FetchDescriptor<CycleEntry>()) {
            keep(day: entry.day, date: entry.date, setDay: { entry.day = $0 }, setDate: { entry.date = $0 })
        }
        return changed
    }
}
