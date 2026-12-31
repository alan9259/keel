package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.ActivityLogEntity
import com.therecalibrationyears.keel.data.db.CheckInEntity
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.data.db.UserProfileEntity
import com.therecalibrationyears.keel.data.sync.OwnershipMigration
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.domain.SyncStatus
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/ProfileTests.swift's ownership tests (signing in to back up and sync, plan §5
 * step 3; closes D21 of the port plan): her rows move to her account, built-ins stay reference data,
 * each row keeps its edit time (R9), and every row is queued (R14).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class OwnershipMigrationTests {
    private val db: MainDatabase = inMemoryDatabase()
    private val now = Instant.parse("2026-12-31T00:00:00Z")
    private val account = "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00"

    @After fun tearDown() = db.close()

    private fun checkIn(owner: String, updated: Instant = now, status: SyncStatus = SyncStatus.PENDING_UPLOAD) =
        CheckInEntity(id = "C0FFEE00-0000-4000-8000-000000000001", date = now, moodRaw = Mood.OKAY.raw, energy = 50, ownerID = owner, createdAt = updated, updatedAt = updated, syncStatusRaw = status.raw)

    @Test fun signingInMovesHerRowsAndLeavesBuiltInsAlone() = runBlocking {
        db.sync().putCheckIn(checkIn("local-abc"))
        db.sync().putActivityLog(ActivityLogEntity("C0FFEE00-0000-4000-8000-000000000002", now, "2026-12-31", "sleep", 7.0, "manual", "local-abc", now, now))
        // An Apple id carried from an iPhone backup is hers too (plan §5, group B).
        db.sync().putProfile(UserProfileEntity(id = "C0FFEE00-0000-4000-8000-000000000003", firstName = "Mischa", trackingStartDate = now, ownerID = "001234.abcdef.0001", createdAt = now, updatedAt = now))
        // A built-in symptom (empty owner) is reference data and isn't swept up.
        db.sync().putSymptom(SymptomEntity(id = "C0FFEE00-0000-4000-8000-000000000004", name = "Hot flushes", categoryRaw = "body", isCustom = false, ownerID = "", createdAt = now, updatedAt = now, syncStatusRaw = SyncStatus.SYNCED.raw))

        assertEquals(3, OwnershipMigration.adopt(account, db))

        assertTrue(db.checkIns().live().all { it.ownerID == account && it.syncStatusRaw == SyncStatus.PENDING_UPLOAD.raw })
        assertEquals(account, db.userProfiles().all().single().ownerID)
        assertEquals(account, db.activityLogs().all().single().ownerID)
        val builtIn = db.symptoms().all().single()
        assertEquals("", builtIn.ownerID)
        assertEquals(SyncStatus.SYNCED.raw, builtIn.syncStatusRaw)
    }

    /** R9: signing in keeps each row's edit time, so a second phone merges by when things were really edited. */
    @Test fun signingInKeepsWhenEachRowWasEdited() = runBlocking {
        val edited = now.minusSeconds(86_400L * 30)
        db.sync().putCheckIn(checkIn("local-abc", updated = edited))
        OwnershipMigration.adopt(account, db)
        assertEquals(edited, db.checkIns().live().single().updatedAt)
    }

    /** R14: rows marked synced although nothing was ever sent (every iPhone up to 1.1.0, an iPhone backup restored here) are queued anyway. */
    @Test fun signingInQueuesRowsAlreadyMarkedSynced() = runBlocking {
        db.sync().putCheckIn(checkIn("local-abc", status = SyncStatus.SYNCED))
        OwnershipMigration.adopt(account, db)
        assertEquals(SyncStatus.PENDING_UPLOAD.raw, db.checkIns().live().single().syncStatusRaw)
    }

    @Test fun signingInWithNoAccountChangesNothing() = runBlocking {
        db.sync().putCheckIn(checkIn("local-abc"))
        assertEquals(0, OwnershipMigration.adopt("", db))
        assertEquals("local-abc", db.checkIns().live().single().ownerID)
    }
}
