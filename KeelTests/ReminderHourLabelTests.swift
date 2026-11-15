import XCTest
@testable import Keel

/// The hydration window's hours read in her own 12 or 24-hour style, not a fixed "08:00".
final class ReminderHourLabelTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func testTwelveHourLocaleShowsAmAndPm() {
        let us = Locale(identifier: "en_US")
        XCTAssertTrue(ReminderHourLabel.text(8, locale: us, calendar: utc).hasPrefix("8:00"))
        XCTAssertTrue(ReminderHourLabel.text(8, locale: us, calendar: utc).uppercased().hasSuffix("AM"))
        XCTAssertTrue(ReminderHourLabel.text(21, locale: us, calendar: utc).hasPrefix("9:00"))
        XCTAssertTrue(ReminderHourLabel.text(21, locale: us, calendar: utc).uppercased().hasSuffix("PM"))
    }

    func testTwentyFourHourLocaleKeepsTheLeadingZero() {
        let gb = Locale(identifier: "en_GB")
        XCTAssertEqual(ReminderHourLabel.text(8, locale: gb, calendar: utc), "08:00")
        XCTAssertEqual(ReminderHourLabel.text(21, locale: gb, calendar: utc), "21:00")
    }

    func testMidnightAndTheLastHour() {
        let gb = Locale(identifier: "en_GB")
        XCTAssertEqual(ReminderHourLabel.text(0, locale: gb, calendar: utc), "00:00")
        XCTAssertEqual(ReminderHourLabel.text(23, locale: gb, calendar: utc), "23:00")
    }
}
