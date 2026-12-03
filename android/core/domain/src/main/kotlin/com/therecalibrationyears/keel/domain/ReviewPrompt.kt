package com.therecalibrationyears.keel.domain

import java.time.Duration
import java.time.Instant

/**
 * When Keel asks her to rate it, using Google Play's own In-App Review (port of iOS
 * `ReviewPrompt`, Keel/Services/ReviewPrompt.swift, same rule). Keel never shows a rating
 * screen of its own and never asks what she thinks first: Play's card is the whole ask
 * (Play's policy), and Play decides whether it actually appears (it keeps its own quota).
 *
 * After she has used Keel for a while, at the end of something she did (a new entry, just
 * saved), never at launch. Not straight after she saved a low or difficult day, and at most
 * once per version and once in [MINIMUM_DAYS_BETWEEN_ASKS].
 */
object ReviewPrompt {
    /** She has had Keel this long (since finishing onboarding on this phone). */
    const val MINIMUM_DAYS_USING = 14L
    /** She has checked in on this many different days. */
    const val MINIMUM_CHECK_IN_DAYS = 3
    /** Apple shows its prompt at most three times a year; the same spacing here. */
    const val MINIMUM_DAYS_BETWEEN_ASKS = 120L

    data class Context(
        val now: Instant,
        /** When she finished onboarding on this phone; null if she hasn't. */
        val onboardedAt: Instant?,
        /** Distinct days with a check-in, the entry just saved included. */
        val checkInDays: Int,
        /** The mood of the entry she just saved. */
        val savedMood: Mood,
        /** A new entry, rather than an edit of one. */
        val isNewEntry: Boolean,
        val lastAskedAt: Instant?,
        val lastAskedVersion: String?,
        val appVersion: String,
    )

    fun shouldAsk(context: Context): Boolean {
        val onboardedAt = context.onboardedAt ?: return false
        if (!context.isNewEntry) return false
        if (context.savedMood.score < Mood.OKAY.score) return false
        if (context.checkInDays < MINIMUM_CHECK_IN_DAYS) return false
        if (Duration.between(onboardedAt, context.now) < Duration.ofDays(MINIMUM_DAYS_USING)) return false
        if (context.lastAskedVersion == context.appVersion) return false
        val lastAskedAt = context.lastAskedAt ?: return true
        return Duration.between(lastAskedAt, context.now) >= Duration.ofDays(MINIMUM_DAYS_BETWEEN_ASKS)
    }
}
