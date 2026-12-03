package com.therecalibrationyears.keel.domain

import java.time.Duration
import java.time.Instant
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Port of KeelTests/ReviewPromptTests.swift (`ReviewPromptTests`, the pure rule). */
class ReviewPromptTest {
    private val now = Instant.parse("2025-12-01T00:00:00Z")
    private fun daysAgo(days: Long) = now.minus(Duration.ofDays(days))

    /** Someone who is due: onboarded 30 days ago, 10 days of check-ins, never asked, just saved a new "Good" entry. */
    private val due = ReviewPrompt.Context(
        now = now, onboardedAt = daysAgo(30), checkInDays = 10, savedMood = Mood.GOOD,
        isNewEntry = true, lastAskedAt = null, lastAskedVersion = null, appVersion = "1.0.1",
    )

    private fun asks(context: ReviewPrompt.Context) = ReviewPrompt.shouldAsk(context)

    @Test fun asksSomeoneWhoIsDue() {
        assertTrue(asks(due))
    }

    @Test fun notInHerFirstTwoWeeks() {
        assertFalse(asks(due.copy(onboardedAt = daysAgo(14).plusSeconds(1))))
        assertTrue(asks(due.copy(onboardedAt = daysAgo(14))))
    }

    @Test fun notBeforeThreeDaysOfCheckIns() {
        assertFalse(asks(due.copy(checkInDays = 2)))
        assertTrue(asks(due.copy(checkInDays = 3)))
    }

    @Test fun notBeforeSheHasFinishedOnboarding() {
        assertFalse(asks(due.copy(onboardedAt = null)))
    }

    @Test fun notStraightAfterALowOrDifficultDay() {
        assertFalse(asks(due.copy(savedMood = Mood.DIFFICULT)))
        assertFalse(asks(due.copy(savedMood = Mood.LOW)))
        for (mood in listOf(Mood.OKAY, Mood.GOOD, Mood.GREAT)) assertTrue(mood.raw, asks(due.copy(savedMood = mood)))
    }

    @Test fun notWhenSheEditsAnEntry() {
        assertFalse(asks(due.copy(isNewEntry = false)))
    }

    @Test fun oncePerVersion() {
        assertFalse(asks(due.copy(lastAskedVersion = "1.0.1", lastAskedAt = daysAgo(400))))
    }

    @Test fun aNewVersionStillWaitsTheGapSinceTheLastAsk() {
        assertFalse(asks(due.copy(lastAskedVersion = "1.0.0", lastAskedAt = daysAgo(120).plusSeconds(1))))
        assertTrue(asks(due.copy(lastAskedVersion = "1.0.0", lastAskedAt = daysAgo(120))))
    }
}
