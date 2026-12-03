import Foundation

/// When Keel asks her to rate it, using Apple's own review prompt (`requestReview`).
/// Keel never shows a rating screen of its own and never asks what she thinks first:
/// Apple's sheet is the whole ask (App Review 5.6.1), and iOS decides whether it
/// actually appears (at most three times in 365 days, and never in TestFlight).
///
/// The moment follows Apple's guidance: after she has used Keel for a while, at the
/// end of something she did (a new entry, just saved), never at launch. Not straight
/// after she saved a low or difficult day, and at most once per version and once in
/// `minimumDaysBetweenAsks`. Android asks with Google Play's In-App Review on the
/// same rule (android `ReviewPrompt`).
enum ReviewPrompt {
    /// She has had Keel this long (since finishing onboarding on this phone).
    static let minimumDaysUsing = 14
    /// She has checked in on this many different days.
    static let minimumCheckInDays = 3
    /// Apple shows the prompt at most three times a year; asking more often only wastes one.
    static let minimumDaysBetweenAsks = 120

    struct Context: Equatable {
        var now: Date
        /// When she finished onboarding on this phone; nil if she hasn't.
        var onboardedAt: Date?
        /// Distinct days with a check-in, the entry just saved included.
        var checkInDays: Int
        /// The mood of the entry she just saved.
        var savedMood: Mood
        /// A new entry, rather than an edit of one.
        var isNewEntry: Bool
        var lastAskedAt: Date?
        var lastAskedVersion: String?
        var appVersion: String
    }

    static func shouldAsk(_ context: Context) -> Bool {
        guard context.isNewEntry,
              context.savedMood.score >= Mood.okay.score,
              context.checkInDays >= minimumCheckInDays,
              let onboardedAt = context.onboardedAt,
              context.now.timeIntervalSince(onboardedAt) >= days(minimumDaysUsing),
              context.lastAskedVersion != context.appVersion
        else { return false }
        guard let lastAskedAt = context.lastAskedAt else { return true }
        return context.now.timeIntervalSince(lastAskedAt) >= days(minimumDaysBetweenAsks)
    }

    private static func days(_ count: Int) -> TimeInterval { TimeInterval(count) * 86_400 }
}
