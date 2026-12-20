package com.therecalibrationyears.keel.domain

import com.therecalibrationyears.keel.domain.StoreOpening.Outcome
import com.therecalibrationyears.keel.domain.StoreOpening.Reason
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Port of KeelTests/StoreOpeningTests.swift (the pure decision). Android opens her records and
 * the health database separately, so where iOS has one `attempt` these take two, and a failure
 * of her records never discards the health database. Reproduced on the emulator on 20 Dec 2026:
 * a damaged keel-main.db was deleted by AndroidX and Keel opened empty at onboarding.
 */
class StoreOpeningTests {
    private class OpenError(message: String = "can't open") : Exception(message)

    private var mainOpens = 0
    private var healthOpens = 0
    private var discarded = 0
    private var closed = 0

    private fun open(
        main: () -> String = { "main" },
        health: () -> String = { "health" },
        classify: (Exception) -> Reason = { Reason.COULD_NOT_OPEN },
    ): Outcome<String, String> = StoreOpening.open(
        openMain = { mainOpens++; main() },
        openHealth = { healthOpens++; health() },
        closeMain = { closed++ },
        discardHealthStore = { discarded++ },
        classify = classify,
    )

    @Test fun opensFirstTimeWithoutTouchingTheHealthStore() {
        val outcome = open()
        assertEquals(Outcome.Opened("main", "health", rebuiltHealthStore = false), outcome)
        assertEquals(0, discarded)
    }

    @Test fun rebuildsOnlyTheHealthStoreWhenThatLetsItOpen() {
        val outcome = open(health = { if (healthOpens == 1) throw OpenError() else "health" })
        assertEquals(Outcome.Opened("main", "health", rebuiltHealthStore = true), outcome)
        assertEquals(1, mainOpens)
        assertEquals(2, healthOpens)
        assertEquals(1, discarded)
    }

    /** Android only: her records failing is reported at once, and the health database is left alone. */
    @Test fun herRecordsFailingNeverTouchesTheHealthStore() {
        val outcome = open(main = { throw OpenError() })
        assertEquals(Reason.COULD_NOT_OPEN, (outcome as Outcome.Failed).failure.reason)
        assertEquals(0, healthOpens)
        assertEquals(0, discarded)
    }

    /** The decision has no way to remove her records: two health failures end in Failed, her records closed. */
    @Test fun twoFailuresReportAndStop() {
        val outcome = open(health = { throw OpenError() })
        assertEquals(Reason.COULD_NOT_OPEN, (outcome as Outcome.Failed).failure.reason)
        assertEquals(2, healthOpens)
        assertEquals(1, discarded)
        assertEquals(1, closed)
    }

    /** Low storage on either attempt is the reason she's told (discarding the health database frees space). */
    @Test fun lowStorageOnEitherAttemptIsTheReason() {
        var calls = 0
        val outcome = open(
            health = { throw OpenError() },
            classify = { calls++; if (calls == 1) Reason.LOW_STORAGE else Reason.COULD_NOT_OPEN },
        )
        assertEquals(Reason.LOW_STORAGE, (outcome as Outcome.Failed).failure.reason)
    }

    @Test fun theLogKeepsTheUnderlyingError() {
        val outcome = open(main = { throw OpenError("file is not a database") })
        assertTrue((outcome as Outcome.Failed).failure.detail.contains("file is not a database"))
    }

    @Test fun littleFreeSpaceMeansLowStorage() {
        assertEquals(Reason.LOW_STORAGE, StoreOpening.reason("anything", 50L * 1024 * 1024))
        assertEquals(Reason.LOW_STORAGE, StoreOpening.reason("anything", StoreOpening.LOW_STORAGE_BYTES - 1))
    }

    @Test fun enoughFreeSpaceAndAnOrdinaryErrorMeansCouldNotOpen() {
        val corrupt = "android.database.sqlite.SQLiteDatabaseCorruptException: file is not a database (code 26 SQLITE_NOTADB)"
        assertEquals(Reason.COULD_NOT_OPEN, StoreOpening.reason(corrupt, StoreOpening.LOW_STORAGE_BYTES))
        assertEquals(Reason.COULD_NOT_OPEN, StoreOpening.reason(corrupt, null))
    }

    /** How Android reports a full disk: `SQLiteFullException`, SQLite's wording, its error code 13. */
    @Test fun diskFullWordingMeansLowStorage() {
        val big = 10_000_000_000L
        assertEquals(Reason.LOW_STORAGE, StoreOpening.reason("android.database.sqlite.SQLiteFullException: database or disk is full (code 13 SQLITE_FULL)", big))
        assertEquals(Reason.LOW_STORAGE, StoreOpening.reason("java.lang.IllegalStateException <- android.database.sqlite.SQLiteFullException", null))
        assertFalse(StoreOpening.reason("(code 1 SQLITE_ERROR)", big) == Reason.LOW_STORAGE)
    }
}
