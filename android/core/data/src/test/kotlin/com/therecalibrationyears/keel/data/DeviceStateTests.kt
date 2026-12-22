package com.therecalibrationyears.keel.data

import android.database.sqlite.SQLiteDatabase
import com.therecalibrationyears.keel.data.backup.BackupService
import com.therecalibrationyears.keel.data.db.DeviceStateEntity
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.UserProfileEntity
import com.therecalibrationyears.keel.domain.NameBasedUuid
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.domain.StoreOpening.Outcome
import com.therecalibrationyears.keel.domain.SyncStatus
import java.io.File
import java.time.Instant
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/DeviceStateTests.swift: this phone's own state, apart from her profile
 * (docs/supabase-migration-plan.md, P1d), and one profile per account.
 *
 * R5: builds up to versionCode 6 kept whether she'd onboarded and connected Health Connect on her
 * profile, so a synced profile would carry them to her next phone, which would then skip onboarding
 * and its Health Connect and reminders steps. They now live in `device_state`, which never syncs.
 *
 * R12: each phone gave her profile a random id, so a second phone would upload a second profile.
 * Every phone now gives it [NaturalKeys.PROFILE_ID].
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class DeviceStateTests {
    @get:Rule val temp = TemporaryFolder()

    private val clock = TestClock()
    private val opened = mutableListOf<MainDatabase>()
    private val healths = mutableListOf<HealthDatabase>()

    @After fun tearDown() { opened.forEach { it.close() }; healths.forEach { it.close() } }

    private fun database() = inMemoryDatabase().also { opened += it }
    private fun health() = HealthDatabase.inMemory(RuntimeEnvironment.getApplication()).also { healths += it }

    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures").isDirectory }

    /**
     * A version 1 database (versionCode 6's, from its upgrade fixture) whose profiles [write] replaces,
     * opened by today's app.
     */
    private fun versionOne(name: String, write: (SQLiteDatabase) -> Unit): MainDatabase? {
        val folder = temp.newFolder(name)
        File(root, "fixtures/upgrade/android/6").listFiles()!!.filter { it.name.contains(".db") }.forEach { it.copyTo(File(folder, it.name)) }
        SQLiteDatabase.openDatabase(File(folder, MainDatabase.FILE_NAME).path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            assertEquals(1, db.version)
            db.execSQL("DELETE FROM user_profile")
            write(db)
        }
        val result = StoreOpener(RuntimeEnvironment.getApplication(), folder).open()
        if (result !is Outcome.Opened) { fail("version 1 didn't open: $result"); return null }
        opened += result.main; healths += result.health
        return result.main
    }

    private val joined = Instant.parse("2025-01-15T08:00:00Z")
    private val edited = Instant.parse("2026-10-20T07:15:30Z")
    private val onboarded = Instant.parse("2025-01-15T09:00:00Z")

    /** A profile as builds up to versionCode 6 left it: a random id, uploaded. */
    private fun earlierProfile(name: String = "Mischa", createdAt: Instant = joined, deletedAt: Instant? = null) = UserProfileEntity(
        id = java.util.UUID.randomUUID().toString().uppercase(), firstName = name, lastName = "R", birthYear = 1977,
        mobile = "0400 000 000", email = "mischa@example.com", pathwayRaw = "both", trackingStartDate = joined,
        ownerID = "local-TEST", createdAt = createdAt, updatedAt = edited, deletedAt = deletedAt, syncStatusRaw = SyncStatus.SYNCED.raw,
    )

    // R5: this phone's state moves off her profile

    /**
     * Version 2 moves this phone's onboarding date and connection off a version 1 profile: connected
     * if a live profile says so, onboarded at the earliest date a live one holds, a removed profile
     * counting for neither (as restore used to decide). Her details come through as they were.
     */
    @Test fun versionTwoMovesThisPhonesStateOffHerProfile() = runBlocking {
        val main = versionOne("v1") { db ->
            fun insert(id: String, name: String, connected: Int, onboardedAt: Long?, deletedAt: Long?) = db.execSQL(
                "INSERT INTO user_profile (id, firstName, mobile, healthConnected, onboardingCompletedAt, trackingStartDate, " +
                    "region, deviceModel, ownerID, createdAt, updatedAt, deletedAt, syncStatusRaw) VALUES (?, ?, '0400 000 000', ?, ?, 0, 'AU', 'Pixel 9', 'local-TEST', ?, ?, ?, 'synced')",
                arrayOf<Any?>(id, name, connected, onboardedAt, joined.toEpochMilli(), edited.toEpochMilli(), deletedAt),
            )
            insert("A", "Mischa", 0, edited.toEpochMilli(), null)
            insert("B", "Second", 0, onboarded.toEpochMilli(), null)
            insert("C", "Removed", 1, joined.toEpochMilli(), edited.toEpochMilli())
        } ?: return@runBlocking
        val users = userRepository(main, clock)

        assertEquals(onboarded, users.onboardingCompletedAt())
        assertFalse(users.healthConnected())
        val a = main.userProfiles().all().single { it.id == "A" }
        assertEquals("0400 000 000", a.mobile)
        assertEquals("AU", a.region)
        assertEquals(edited, a.updatedAt)
        assertEquals(SyncStatus.SYNCED.raw, a.syncStatusRaw)
    }

    /** A connected install stays connected; one with no profile at all starts empty. */
    @Test fun versionTwoKeepsAConnectionAndStartsAnEmptyPhoneEmpty() = runBlocking {
        for (withProfile in listOf(true, false)) {
            val main = versionOne("v1-$withProfile") { db ->
                if (withProfile) {
                    db.execSQL(
                        "INSERT INTO user_profile (id, firstName, healthConnected, onboardingCompletedAt, trackingStartDate, ownerID, createdAt, updatedAt, syncStatusRaw) " +
                            "VALUES ('A', 'Mischa', 1, ${onboarded.toEpochMilli()}, 0, 'local-TEST', 0, 0, 'synced')",
                    )
                }
            } ?: return@runBlocking
            val users = userRepository(main, clock)
            assertEquals(withProfile, users.healthConnected())
            assertEquals(if (withProfile) onboarded else null, users.onboardingCompletedAt())
            assertEquals(withProfile, users.observeOnboarded().first())
        }
    }

    /**
     * Fails before P1d: connecting Health Connect and finishing onboarding touched her profile, which
     * marked it for upload, so the next sync would have sent this phone's state to her others.
     */
    @Test fun thisPhonesStateNeverMarksHerProfileForUpload() = runBlocking {
        val db = database()
        db.userProfiles().upsert(earlierProfile().copy(id = NaturalKeys.PROFILE_ID))
        val users = userRepository(db, clock)

        users.setHealthConnected(true)
        users.markOnboardingCompleted(onboarded)

        val profile = users.currentProfile()!!
        assertEquals(edited, profile.updatedAt)
        assertEquals(SyncStatus.SYNCED.raw, profile.syncStatusRaw)
        assertTrue(users.healthConnected())
        assertEquals(onboarded, users.onboardingCompletedAt())
    }

    /** A restore leaves this phone's record exactly as it was. */
    @Test fun aRestoreKeepsThisPhonesRecord() = runBlocking {
        val source = database()
        userRepository(source, clock).upsertProfile("Mischa", null, null)
        val data = BackupService(source, health(), clock) { "1.0.0" }.exportData()

        val db = database()
        db.deviceState().upsert(DeviceStateEntity(onboardingCompletedAt = onboarded, healthConnected = true))
        val service = BackupService(db, health(), clock) { "1.0.0" }
        service.restore(service.decode(data))

        assertEquals(DeviceStateEntity(onboardingCompletedAt = onboarded, healthConnected = true), db.deviceState().get())
    }

    /** "Delete all my data" removes this phone's record too, so she onboards again. */
    @Test fun deletingEverythingRemovesThisPhonesRecord() = runBlocking {
        val db = database()
        val health = health()
        val users = userRepository(db, clock)
        users.setHealthConnected(true)
        users.markOnboardingCompleted()

        RecordEraser(db, health).deleteEverything()

        assertNull(db.deviceState().get())
        assertFalse(users.observeOnboarded().first())
        assertFalse(users.healthConnected())
    }

    /** An export says what this phone is and whether it's connected, whatever the archive it came from said. */
    @Test fun anExportDescribesThisPhone() = runBlocking {
        val db = database()
        userRepository(db, clock).apply { upsertProfile("Mischa", null, null); setHealthConnected(true) }
        val backup = BackupService(db, health(), clock, { testDevice }) { "1.0.0" }.export()
        assertTrue(backup.phone.healthConnected)
        assertEquals(testDevice.localeID, backup.phone.localeID)
        assertEquals(testDevice.timeZoneID, backup.phone.timeZoneID)
        assertEquals(testDevice.appVersion, backup.phone.appVersion)
        assertEquals(testDevice.deviceModel, backup.phone.deviceModel)
        assertEquals(testDevice.osVersion, backup.phone.osVersion)
    }

    // R12: one profile per account

    /** Fails on builds up to versionCode 6: each phone drew its own random id, so sync would keep two. */
    @Test fun everyPhoneGivesHerProfileTheSameId() = runBlocking {
        val ids = (0 until 2).map { userRepository(database(), clock).upsertProfile("Mischa", null, null).id }
        assertEquals(listOf(NaturalKeys.PROFILE_ID, NaturalKeys.PROFILE_ID), ids)
        assertTrue(NameBasedUuid.isNameBased(NaturalKeys.PROFILE_ID))
        val fromTheProfileScreen = userRepository(database(), clock).updateBasicInfo("Mischa", null, null, null, null)
        assertEquals(NaturalKeys.PROFILE_ID, fromTheProfileScreen.id)
    }

    /** An earlier build's profile moves to the fixed id at launch, otherwise as it was. */
    @Test fun anEarlierProfileMovesToTheFixedId() = runBlocking {
        val db = database()
        val earlier = earlierProfile()
        db.userProfiles().upsert(earlier)
        val users = userRepository(db, clock)

        users.giveProfileItsId()

        assertEquals(listOf(earlier.copy(id = NaturalKeys.PROFILE_ID)), db.userProfiles().all())
        users.giveProfileItsId() // the second run changes nothing
        assertEquals(listOf(earlier.copy(id = NaturalKeys.PROFILE_ID)), db.userProfiles().all())
    }

    /** Several profiles become the one the app shows (the oldest live one), even when another was edited later. */
    @Test fun severalProfilesBecomeTheOneTheAppShows() = runBlocking {
        val db = database()
        db.userProfiles().upsert(earlierProfile("Removed", createdAt = joined.minusSeconds(86_400), deletedAt = edited))
        db.userProfiles().upsert(earlierProfile("Mischa"))
        db.userProfiles().upsert(earlierProfile("Later", createdAt = joined.plusSeconds(86_400)).copy(updatedAt = edited.plusSeconds(3_600)))
        val users = userRepository(db, clock)
        assertEquals("Mischa", users.currentProfile()?.firstName)

        users.giveProfileItsId()

        val profiles = db.userProfiles().all()
        assertEquals(listOf("Mischa"), profiles.map { it.firstName })
        assertEquals(NaturalKeys.PROFILE_ID, profiles.single().id)
    }

    @Test fun whichProfileIsKept() {
        val older = Instant.ofEpochSecond(1_000)
        val newer = Instant.ofEpochSecond(2_000)
        fun first(a: NaturalKeys.ProfileCandidate, b: NaturalKeys.ProfileCandidate) = NaturalKeys.profileKeptFirst.compare(a, b) < 0
        // A live one over a removed one, even a removed one that's older.
        assertTrue(first(NaturalKeys.ProfileCandidate(true, newer, false, "A"), NaturalKeys.ProfileCandidate(false, older, true, "B")))
        // Then the older.
        assertTrue(first(NaturalKeys.ProfileCandidate(true, older, false, "B"), NaturalKeys.ProfileCandidate(true, newer, true, "A")))
        // Then the one already on the fixed id, then a fixed order.
        assertTrue(first(NaturalKeys.ProfileCandidate(true, older, true, "B"), NaturalKeys.ProfileCandidate(true, older, false, "A")))
        assertTrue(first(NaturalKeys.ProfileCandidate(true, older, false, "A"), NaturalKeys.ProfileCandidate(true, older, false, "B")))
        assertFalse(first(NaturalKeys.ProfileCandidate(true, older, false, "B"), NaturalKeys.ProfileCandidate(true, older, false, "A")))
    }

    /** A backup from an earlier build (or another phone) restores onto the fixed id. */
    @Test fun aRestoredProfileTakesTheFixedId() = runBlocking {
        val source = database()
        source.userProfiles().upsert(earlierProfile())
        val data = BackupService(source, health(), clock) { "1.0.0" }.exportData()
        val db = database()
        val service = BackupService(db, health(), clock) { "1.0.0" }
        val backup = service.decode(data)
        assertNotEquals(NaturalKeys.PROFILE_ID, backup.profiles.single().id)

        service.restore(backup)

        assertEquals(listOf(NaturalKeys.PROFILE_ID), db.userProfiles().all().map { it.id })
        assertEquals("Mischa", db.userProfiles().all().single().firstName)
    }
}
