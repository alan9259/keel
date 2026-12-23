package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.EntryDaysDao
import java.time.ZoneId

/**
 * Keeps every dose, activity and period day on its day where the phone is (iOS
 * `EntryDays.keepOnTheirDays`; plan P1e, R6), for the app layer, which never reaches a DAO itself
 * (plan R10's guard, `WritePathGuardTests`).
 */
class EntryDayRepository(private val dao: EntryDaysDao) {
    /** Returns whether anything moved. */
    suspend fun keepOnTheirDays(zone: ZoneId): Boolean = dao.keepOnTheirDays(zone)
}
