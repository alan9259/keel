package com.therecalibrationyears.keel.data.sync

import com.therecalibrationyears.keel.data.db.MainDatabase

/**
 * Moves her rows to her account when she signs in to back up and sync (plan §5 step 3; port of iOS
 * `OwnershipMigration`, closing D21 of the port plan), so they upload under it. Local reads don't
 * filter by owner, so nothing she sees changes.
 *
 * Each row keeps its `updatedAt` (R9): a second phone, or the same backup restored on two phones,
 * then merges by when things were really edited, not by when she signed in. Every row of hers is
 * queued for upload whatever its status says (R14). Built-in symptoms are reference data
 * (`ownerID == ""`) and stay as they are; every other row is hers, whichever owner it had (a
 * `local-…` id, or an Apple id from an iPhone backup). The caller runs it in the transaction that
 * records her account, so it can't half happen.
 */
object OwnershipMigration {
    /** Returns how many rows it moved or queued. */
    suspend fun adopt(account: String, main: MainDatabase): Int {
        if (account.isEmpty()) return 0
        val dao = main.sync()
        return dao.adoptProfiles(account) + dao.adoptCheckIns(account) + dao.adoptSymptoms(account) +
            dao.adoptSymptomChoices(account) + dao.adoptCheckInSymptoms(account) + dao.adoptCycleEntries(account) +
            dao.adoptMedications(account) + dao.adoptMedicationLogs(account) + dao.adoptActivityLogs(account) +
            // Kept on the phone only, but stamped too so every row has one owner.
            dao.adoptInsights(account)
    }

    /**
     * Rows that took this phone's local id while she was signing in (a write read the owner just
     * before her account was recorded and saved just after the move): hers too. Each pass runs it
     * first, in the transaction it reads her pending rows in. Returns how many it moved.
     */
    suspend fun adoptStrays(account: String, main: MainDatabase): Int {
        if (account.isEmpty()) return 0
        val dao = main.sync()
        return dao.adoptStrayProfiles(account) + dao.adoptStrayCheckIns(account) + dao.adoptStraySymptoms(account) +
            dao.adoptStraySymptomChoices(account) + dao.adoptStrayCheckInSymptoms(account) + dao.adoptStrayCycleEntries(account) +
            dao.adoptStrayMedications(account) + dao.adoptStrayMedicationLogs(account) + dao.adoptStrayActivityLogs(account)
    }
}
