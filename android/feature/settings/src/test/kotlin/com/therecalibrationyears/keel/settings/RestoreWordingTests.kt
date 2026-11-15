package com.therecalibrationyears.keel.settings

import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Test

/** The restore card's counts read as English for one and for many. */
class RestoreWordingTests {
    private val at = Instant.parse("2026-10-20T08:15:00Z")

    /** Regression: one of anything read "1 check-ins", "1 cycle entries". */
    @Test fun oneOfEachIsSingular() {
        assertEquals(
            "This restores 1 check-in, 1 medication and 1 cycle entry from a backup made 20 Oct 2026, 6:15 pm. Your current data will be overwritten.",
            RestoreWording.confirm(BackupPreview(1, 1, 1, at), "20 Oct 2026, 6:15 pm"),
        )
        assertEquals("1 check-in · 1 med · 1 cycle entry", RestoreWording.done(RestoreSummary(1, 1, 1)))
    }

    @Test fun manyAndNoneArePlural() {
        assertEquals(
            "This restores 12 check-ins, 3 medications and 0 cycle entries from a backup made today. Your current data will be overwritten.",
            RestoreWording.confirm(BackupPreview(12, 3, 0, at), "today"),
        )
        assertEquals("0 check-ins · 2 meds · 7 cycle entries", RestoreWording.done(RestoreSummary(0, 2, 7)))
    }
}
