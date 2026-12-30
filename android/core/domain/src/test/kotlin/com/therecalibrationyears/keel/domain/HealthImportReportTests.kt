package com.therecalibrationyears.keel.domain

import com.therecalibrationyears.keel.domain.HealthImportReport.Outcome
import java.time.Instant
import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Android-only (no iOS original yet): the last import, one line per item on Keel's Health Connect
 * list, so a screen with no data says why. Added for a Samsung tester whose data reached Health
 * Connect, and was read by Keel, but never showed (30 Dec 2026).
 */
class HealthImportReportTests {
    private val at = Instant.parse("2026-12-30T10:14:00Z")
    private val d1 = LocalDate.of(2026, 12, 28)
    private val d2 = LocalDate.of(2026, 12, 29)

    private fun outcomes(report: HealthImportReport) = report.items.associate { it.id to it.outcome }

    @Test fun everyItemHasALineInTheListsOrder() {
        val report = HealthImportReport.of(HealthSnapshot(), emptySet(), at)
        assertEquals(HealthSyncCatalog.all.map { it.id }, report.items.map { it.id })
        assertEquals(HealthSyncCatalog.all.map { it.label }, report.items.map { it.label })
        assertEquals(at, report.at)
        assertFalse(report.saveFailed)
    }

    @Test fun daysReadAreCountedPerItem() {
        val snapshot = HealthSnapshot(
            sleepByDay = mapOf(d1 to 7.5, d2 to 6.9),
            activityAmounts = mapOf("steps" to mapOf(d1 to 4000.0, d2 to 5500.0), "exercise" to mapOf(d2 to 45.0)),
            vitals = listOf(
                HealthSnapshot.VitalSeries("heartRate", "bpm", mapOf(d2 to 70.0)),
                HealthSnapshot.VitalSeries("restingHeartRate", "bpm", mapOf(d1 to 58.0, d2 to 57.0)),
            ),
            menstrualFlow = mapOf(d1 to FlowLevel.MEDIUM),
        )
        val outcomes = outcomes(HealthImportReport.of(snapshot, emptySet(), at))
        assertEquals(Outcome.Read(2), outcomes["sleep"])
        assertEquals(Outcome.Read(2), outcomes["steps"])
        assertEquals(Outcome.Read(1), outcomes["exercise"])
        assertEquals("heart vitals count a day once, whichever reading it has", Outcome.Read(2), outcomes["heartVitals"])
        assertEquals(Outcome.Read(1), outcomes["periods"])
        assertEquals("allowed, read, and Health Connect had none", Outcome.Read(0), outcomes["bodyWeight"])
    }

    @Test fun aZeroIsNotADayWithData() {
        val snapshot = HealthSnapshot(activityAmounts = mapOf("steps" to mapOf(d1 to 0.0, d2 to 12.0)))
        assertEquals(Outcome.Read(1), outcomes(HealthImportReport.of(snapshot, emptySet(), at))["steps"])
    }

    @Test fun notAllowedFailedAndSwitchedOffAreNamed() {
        val snapshot = HealthSnapshot(
            sleepByDay = mapOf(d1 to 7.5),
            readFailures = mapOf("steps" to "SecurityException"),
            notAllowed = setOf("bodyWeight", "periods"),
        )
        val outcomes = outcomes(HealthImportReport.of(snapshot, disabled = setOf("sleep", "periods"), at))
        assertEquals(Outcome.Failed("SecurityException"), outcomes["steps"])
        assertEquals(Outcome.NotAllowed, outcomes["bodyWeight"])
        assertEquals("switched off in Keel comes first, even with data read", Outcome.SwitchedOff, outcomes["sleep"])
        assertEquals(Outcome.SwitchedOff, outcomes["periods"])
    }

    @Test fun aFailedSaveIsCarried() {
        assertTrue(HealthImportReport.of(HealthSnapshot(), emptySet(), at, saveFailed = true).saveFailed)
    }
}
