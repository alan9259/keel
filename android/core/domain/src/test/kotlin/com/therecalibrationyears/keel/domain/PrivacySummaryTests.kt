package com.therecalibrationyears.keel.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Port of KeelTests/PrivacySummaryTests.swift: the Android summary (the owner's iOS wording, kept
 * where it's true on Android), checked against the copy rules and what Keel on Android does.
 */
class PrivacySummaryTests {
    private val summary = PrivacySummary.android
    private val allText = summary.shortVersion + summary.columns + listOf(PrivacySummary.TITLE, summary.lastUpdated) +
        summary.atAGlance.flatMap { listOf(it.what, it.kept, it.access, it.retention) }

    @Test fun tableColumnsFollowTheDraft() =
        assertEquals(listOf("Your information", "Where it is kept", "Access", "Retention and deletion"), summary.columns)

    /** The iOS rows, less "Device backups": Google backup and device transfer exclude Keel (plan D9). */
    @Test fun theIosRowsWithEveryColumnFilled() {
        assertEquals(
            listOf(
                "Check-ins, notes, symptoms, periods, medications and treatments", "Optional profile details",
                "Imported Health Connect readings", "Text created through voice input",
                "Exported summaries and Keel backups", "Support correspondence",
            ),
            summary.atAGlance.map { it.what },
        )
        summary.atAGlance.forEach { assertFalse(it.what, it.kept.isEmpty() || it.access.isEmpty() || it.retention.isEmpty()) }
    }

    @Test fun noDashesAndAustralianSpelling() = allText.forEach {
        assertFalse(it, it.contains("—") || it.contains("–"))
        assertFalse(it, it.contains("Authorized"))
    }

    /** The deletion it names must exist under that name. */
    @Test fun namesTheRealDeleteControl() = assertTrue(allText.any { it.contains("Delete all my data") })

    /** Nothing that's only true on an iPhone: Apple's AI features, Apple Health, iCloud or iPhone backups. */
    @Test fun saysNothingThatIsOnlyTrueOnAnIphone() = allText.forEach {
        for (word in listOf("iPhone", "Apple", "iCloud", "AI ")) assertFalse(it, it.contains(word))
        assertFalse(it, it.contains("own backups"))
    }
}
