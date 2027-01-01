package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.backup.BackupService
import com.therecalibrationyears.keel.data.db.CheckInEntity
import com.therecalibrationyears.keel.data.db.HealthActivitySampleEntity
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.HealthSampleEntity
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.sync.HealthRemovals
import com.therecalibrationyears.keel.data.sync.RemoteApplier
import com.therecalibrationyears.keel.data.sync.SyncEngine
import com.therecalibrationyears.keel.data.sync.SyncReport
import com.therecalibrationyears.keel.data.sync.toRemoteRecord
import com.therecalibrationyears.keel.domain.DoseSchedule
import com.therecalibrationyears.keel.domain.DoseSlot
import com.therecalibrationyears.keel.domain.FlowLevel
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.domain.SymptomCatalog
import com.therecalibrationyears.keel.domain.SymptomCategory
import com.therecalibrationyears.keel.domain.SyncStatus
import com.therecalibrationyears.keel.domain.TreatmentDraft
import com.therecalibrationyears.keel.domain.TreatmentKind
import com.therecalibrationyears.keel.sync.FakeSyncProvider
import com.therecalibrationyears.keel.sync.FakeSyncServer
import com.therecalibrationyears.keel.sync.JsonValue
import com.therecalibrationyears.keel.sync.RecordType
import com.therecalibrationyears.keel.sync.SyncCount
import com.therecalibrationyears.keel.sync.SyncError
import com.therecalibrationyears.keel.sync.SyncMode
import com.therecalibrationyears.keel.sync.SyncWire
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.UUID
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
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
 * Port of KeelTests/SyncScenarioTests.swift (plan §12.2, L4; P3b), against [FakeSyncServer], which
 * `SyncContractTests` holds to the server's own contract cases. Each phone is an in-memory database
 * with its own engine and repositories, signed in to one account on one server. The scenario names
 * are iOS's (`android/docs/test-parity.md`); S13 and S17 for the app are app `KeelAppControllerTests`.
 *
 * Time moves on a shared clock, a second every time anything reads it, so every edit is later than
 * the one before it, as on a real phone.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SyncScenarioTests {
    @get:Rule val tmp = TemporaryFolder()

    private val account = "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00"
    private val world = World()
    private val server = FakeSyncServer { world.instant }
    private val phones = mutableListOf<Phone>()

    @After fun tearDown() = phones.forEach { it.close() }

    /** The time every phone shares; each read moves it on a second. */
    class World(var instant: Instant = Instant.parse("2026-12-30T22:00:00Z")) {
        @Synchronized fun next(): Instant = instant.plusSeconds(1).also { instant = it }
    }

    class PhoneClock(private val world: World, var zone: ZoneId) : KeelClock {
        override fun now(): Instant = world.next()
        override fun zone(): ZoneId = zone
    }

    /** One phone: its databases, its engine on the shared server, and the repositories the app uses. */
    inner class Phone(zone: ZoneId) {
        val clock = PhoneClock(world, zone)
        val main: MainDatabase = MainDatabase.inMemory(RuntimeEnvironment.getApplication())
        val health: HealthDatabase = HealthDatabase.inMemory(RuntimeEnvironment.getApplication())
        val provider = FakeSyncProvider(server, account)
        val engine = SyncEngine(main, health, { provider }, { "1.1.0" }, clock)
        val outcomes = mutableListOf<RemoteApplier.Outcome>()
        /** What the app stamps on new rows: her account while she syncs, else this phone's id. */
        val owner: suspend () -> String = { engine.accountId() ?: "local-phone" }
        private val settings = SettingsStore(tempDataStore(tmp.newFolder()))
        val checkIns = CheckInRepository(main.checkIns(), owner, clock)
        val medications = MedicationRepository(main.medications(), owner, clock)
        val symptoms = SymptomRepository(main.symptoms(), main.checkIns(), settings, owner, clock)
        val users = UserRepository(main.userProfiles(), main.deviceState(), owner, clock) { testDevice }
        val cycle = CycleRepository(main.cycle(), owner, clock)
        val activities = ActivityRepository(main.activityLogs(), clock, owner)

        init {
            engine.afterPull = { outcomes += it }
            runBlocking { symptoms.syncBuiltIns() }
        }

        suspend fun signIn(account: String = this@SyncScenarioTests.account) {
            engine.chooseToSync()
            engine.signedIn(account)
        }

        suspend fun sync(): SyncReport? = engine.syncNow()

        /** A pass that ran, with its report. */
        suspend fun synced(): SyncReport = engine.syncNow() ?: error("no pass ran") // not-copy: test

        suspend fun counts(account: String = this@SyncScenarioTests.account) = engine.counts(account)

        suspend fun checkIn(id: String) = main.sync().oneCheckIn(id)

        fun close() {
            main.close()
            health.close()
        }
    }

    private fun phone(zone: ZoneId = ZoneId.of("Australia/Sydney")) = Phone(zone).also { phones += it }

    private fun serverCounts(): Map<String, SyncCount> = server.counts(account).associate { it.table to SyncCount(it.live, it.tombstones) }

    private val none = SyncCount(0, 0)

    private fun draft(name: String) = TreatmentDraft(name = name, kind = TreatmentKind.SUPPLEMENT)

    private data class Seeded(val checkIn: CheckInEntity, val deleted: CheckInEntity, val medicineId: String, val customId: String, val builtInId: String)

    /**
     * A database like a real one: a profile, her own symptom and a moved built-in, a medicine and a
     * dose, check-ins linked to both kinds of symptom, a deleted check-in, a period day and an activity.
     */
    private suspend fun seed(p: Phone, day: LocalDate = LocalDate.of(2026, 12, 30)): Seeded {
        p.users.upsertProfile("Mischa", null, null)
        val custom = p.symptoms.findOrCreateCustom("Restless arms", SymptomCategory.BODY.raw)
        val builtIn = p.main.symptoms().all().first { !it.isCustom && it.name == "Hot flushes" }
        p.symptoms.move(builtIn, SymptomCategory.SLEEP.raw)
        val medicine = p.medications.add(draft("Estradiol gel"))
        p.medications.setTaken(medicine, day, null, true)
        val date = day.atStartOfDay(p.clock.zone()).toInstant().plusSeconds(9 * 3600)
        val checkIn = p.checkIns.create(Mood.GOOD, 70, "Slept well", listOf(SymptomPick(custom.id, 2), SymptomPick(builtIn.id, 3)), date)
        val deleted = p.checkIns.create(Mood.LOW, 20, null, emptyList(), date)
        p.checkIns.delete(deleted.id)
        p.cycle.setFlow(FlowLevel.MEDIUM, day)
        p.activities.setAmount("water", day, 4.0)
        return Seeded(checkIn, deleted, medicine.id, custom.id, builtIn.id)
    }

    /** Every row of hers marked synced, as every iPhone up to 1.1.0 marked them (R14). */
    private fun markEverythingSynced(p: Phone) {
        val db = p.main.openHelper.writableDatabase
        for (table in listOf("user_profile", "check_in", "symptom", "symptom_choice", "check_in_symptom", "cycle_entry", "medication", "medication_log", "activity_log")) {
            db.execSQL("UPDATE $table SET syncStatusRaw = 'synced'") // not-copy: SQL
        }
    }

    // S1, S2, S3

    /**
     * S1: the first upload of a full database, every row marked synced as on every iPhone today
     * (R14). Everything arrives, built-ins stay on the phone, and the counts match.
     */
    @Test fun s1_FirstUploadOfAFullStoreThatSaysItIsSynced() = runBlocking {
        val a = phone()
        seed(a)
        markEverythingSynced(a)

        a.signIn()
        val report = a.synced()

        assertNull(report.failure)
        assertEquals(true, report.verified)
        assertEquals(SyncMode.SYNCING, a.engine.mode())
        assertEquals(a.counts().filterValues { it != none }, serverCounts().filterValues { it != none })
        assertEquals(SyncCount(1, 1), serverCounts()[RecordType.CHECK_IN])
        assertEquals("built-ins stay on the phone", SyncCount(1, 0), serverCounts()[RecordType.SYMPTOM])
        assertEquals(SyncCount(1, 0), serverCounts()[RecordType.SYMPTOM_CHOICE])
        assertEquals(SyncCount(1, 0), serverCounts()[RecordType.PROFILE])
        assertEquals(SyncCount(2, 0), serverCounts()[RecordType.CHECK_IN_SYMPTOM])
        assertTrue(a.main.sync().pendingCheckIns(account).isEmpty())
        assertTrue(a.main.checkIns().live().all { it.ownerID == account && it.syncStatusRaw == SyncStatus.SYNCED.raw })
    }

    /** S2: the app killed (or the signal lost) part way through the upload resumes where it stopped, with nothing doubled. */
    @Test fun s2_AnUploadCutOffPartWayResumesWithNoDuplicates() = runBlocking {
        val a = phone()
        repeat(7) { a.checkIns.create(Mood.OKAY, it * 10, null, emptyList(), a.clock.now()) }
        a.engine.batchSize = 2
        a.signIn()
        a.provider.requestsLeft = 4   // config, then three pushes of the check-ins

        val cut = a.synced()
        assertNotNull(cut.failure)
        val sentBefore = a.main.checkIns().live().count { it.syncStatusRaw == SyncStatus.SYNCED.raw }
        assertTrue("the batches before the cut were saved as sent", sentBefore > 0)
        assertTrue(sentBefore < 7)

        a.provider.requestsLeft = null
        val resumed = a.synced()
        assertNull(resumed.failure)
        assertEquals("only what hadn't gone", 7 - sentBefore, resumed.pushed)
        assertEquals(SyncCount(7, 0), serverCounts()[RecordType.CHECK_IN])
        assertEquals(true, resumed.verified)
    }

    /** S3: what she logs offline uploads once she's back. */
    @Test fun s3_OfflineEditsUploadLater() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.offline = true
        a.checkIns.create(Mood.GOOD, 60, "On the plane", emptyList(), a.clock.now())

        val offline = a.synced()
        assertEquals("offline", offline.failure)
        assertEquals(1, a.engine.unsentCount())

        a.provider.offline = false
        a.sync()
        assertEquals(0, a.engine.unsentCount())
        assertEquals(SyncCount(1, 0), serverCounts()[RecordType.CHECK_IN])
    }

    // S4, S5

    /**
     * S4 (R8): an edit she makes while its row is on its way isn't lost. Up to 1.1.0 the iOS engine
     * marked every row it had sent as synced, the edit included, so it never uploaded.
     */
    @Test fun s4_AnEditMadeDuringAPushIsNotLost() = runBlocking {
        val a = phone()
        a.signIn()
        val entry = a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        var edited = false
        a.provider.duringPush = {
            if (!edited) {
                edited = true
                a.checkIns.update(entry.id, Mood.GREAT, 90, "Changed while sending", emptyList())
            }
        }

        a.sync()
        assertEquals("her edit is still to go", SyncStatus.PENDING_UPLOAD.raw, a.checkIn(entry.id)!!.syncStatusRaw)
        a.sync()
        val stored = server.stored(RecordType.CHECK_IN, account, entry.id)!!
        assertEquals(JsonValue.IntV(90), stored["energy"])
        assertEquals(JsonValue.Str("Changed while sending"), stored["notes"])
        assertEquals(SyncStatus.SYNCED.raw, a.checkIn(entry.id)!!.syncStatusRaw)
    }

    /** S5: the same entry edited on two phones: the later edit wins on both, whichever syncs first. */
    @Test fun s5_TheLaterEditWinsOnBothPhones() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val entry = a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        b.signIn()
        b.sync()
        val onB = b.checkIn(entry.id)!!

        // A's edit is earlier; B's later. B syncs first, then A, whose older edit is dropped.
        val now = world.instant
        a.main.sync().putCheckIn(a.checkIn(entry.id)!!.copy(energy = 30, updatedAt = now.plusSeconds(10), syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw))
        b.main.sync().putCheckIn(onB.copy(energy = 80, updatedAt = now.plusSeconds(20), syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw))
        b.sync()
        val report = a.synced()
        assertEquals("the server kept B's later edit", 1, report.dropped)

        assertEquals("and A takes it", 80, a.checkIn(entry.id)!!.energy)
        assertEquals(80, b.checkIn(entry.id)!!.energy)
        assertEquals(JsonValue.IntV(80), server.stored(RecordType.CHECK_IN, account, entry.id)!!["energy"])
    }

    /**
     * S5 after signing in (R9): the same backup restored on two phones, and an entry edited on one of
     * them since. The other phone signs in later; its older copy must not win. Up to 1.1.0 (iOS)
     * signing in set every row's time to that moment, so the older copy won everywhere.
     */
    @Test fun s5_AfterSigningInAnOlderCopyDoesNotWin() = runBlocking {
        val id = UUID.randomUUID().toString().uppercase()
        val backupTime = world.instant.minusSeconds(86_400L * 30)
        fun row(owner: String, energy: Int, updated: Instant) =
            CheckInEntity(id = id, date = backupTime, moodRaw = Mood.OKAY.raw, energy = energy, ownerID = owner, createdAt = backupTime, updatedAt = updated)
        val b = phone()
        b.main.sync().putCheckIn(row("local-b", 70, world.instant.minusSeconds(86_400)))
        b.signIn()
        b.sync()

        val a = phone()
        a.main.sync().putCheckIn(row("local-a", 20, backupTime))
        a.signIn()
        a.sync()

        assertEquals(70, a.checkIn(id)!!.energy)
        assertEquals(JsonValue.IntV(70), server.stored(RecordType.CHECK_IN, account, id)!!["energy"])
    }

    // S6, S7, S8, S9, S10

    /** S6: a deletion reaches the other phone, and a medicine stopped there loses its reminders here. */
    @Test fun s6_ADeleteReachesTheOtherPhoneAndEndsItsReminders() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val entry = a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        val medicine = a.medications.add(draft("Magnesium"))
        a.sync()
        b.signIn()
        b.sync()
        assertEquals(listOf(entry.id), b.checkIns.all().map { it.id })
        assertEquals(listOf(medicine.id), b.medications.active().map { it.id })

        a.checkIns.delete(entry.id)
        a.medications.archive(medicine.id)
        a.sync()
        b.sync()

        assertTrue(b.checkIns.all().isEmpty())
        assertNotNull("a tombstone, as on the server", b.checkIn(entry.id)!!.deletedAt)
        assertTrue(b.medications.active().isEmpty())
        assertTrue(medicine.id in b.outcomes.last().endedMedicines)
    }

    /** S7 (R4): the same dose logged on two phones is one row. */
    @Test fun s7_TheSameDoseFromTwoPhonesIsOneRow() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val medicine = a.medications.add(draft("Estradiol gel"))
        a.sync()
        b.signIn()
        b.sync()
        val onB = b.main.sync().oneMedication(medicine.id)!!
        val day = LocalDate.of(2026, 12, 31)

        a.medications.setTaken(medicine, day, null, true)
        b.medications.setTaken(onB, day, null, true)
        a.sync()
        b.sync()
        a.sync()

        assertEquals(SyncCount(1, 0), serverCounts()[RecordType.MEDICATION_LOG])
        assertEquals(1, a.main.medications().allLogs().size)
        assertEquals(1, b.main.medications().allLogs().size)
    }

    /**
     * S8: a new phone signing in to an account with data gets her records, keeps this phone's own
     * questions (onboarding, Health Connect) unanswered, and has one profile. (That onboarding then
     * skips her profile is P3c's screens.)
     */
    @Test fun s8_ANewPhoneGetsHerRecordsAndStillAsksItsOwnQuestions() = runBlocking {
        val a = phone()
        seed(a)
        a.users.setHealthConnected(true)
        a.users.markOnboardingCompleted(a.clock.now())
        a.signIn()
        a.sync()

        val b = phone()
        b.signIn()
        val report = b.synced()

        assertEquals(true, report.verified)
        assertEquals("Mischa", b.users.currentProfile()?.firstName)
        assertEquals(1, b.main.userProfiles().all().size)
        assertEquals(1, b.checkIns.all().size)
        assertNull(b.users.onboardingCompletedAt())
        assertFalse(b.users.healthConnected())
        assertEquals(a.counts(), b.counts())
    }

    /**
     * S9 (R3): a phone whose clock is a day behind still gets everything. Up to 1.1.0 the iOS cursor
     * was the latest edit time seen, so its rows fell behind the other phone's cursor for ever.
     */
    @Test fun s9_APhoneWhoseClockIsADayBehindStillGetsEverything() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        b.signIn()
        b.sync()

        val late = b.checkIns.create(Mood.LOW, 10, "Clock behind", emptyList(), b.clock.now())
        b.main.sync().putCheckIn(b.checkIn(late.id)!!.copy(updatedAt = world.instant.minusSeconds(86_400)))
        b.sync()
        a.sync()

        assertNotNull(a.checkIn(late.id))
        assertEquals(2, a.checkIns.all().size)
    }

    /** S10 (R6): phones in different time zones agree on the day of a dose, a period day and an activity: the day she logged it for. */
    @Test fun s10_PhonesInDifferentZonesAgreeOnDays() = runBlocking {
        val a = phone(ZoneId.of("Australia/Sydney"))
        a.signIn()
        val monday = LocalDate.of(2026, 3, 2)
        val medicine = a.medications.add(draft("Magnesium"))
        a.medications.setTaken(medicine, monday, null, true)
        a.cycle.setFlow(FlowLevel.LIGHT, monday)
        a.activities.setAmount("water", monday, 2.0)
        a.sync()

        val la = ZoneId.of("America/Los_Angeles")
        val b = phone(la)
        b.signIn()
        b.sync()

        val losAngelesMonday = monday.atStartOfDay(la).toInstant()
        assertEquals(listOf("2026-03-02"), b.main.medications().allLogs().map { it.day })
        assertEquals(listOf(losAngelesMonday), b.main.medications().allLogs().map { it.date })
        assertEquals(listOf("2026-03-02"), b.main.cycle().all().map { it.day })
        assertEquals(listOf("2026-03-02"), b.main.activityLogs().all().map { it.day })
        assertTrue(b.medications.isTaken(b.main.sync().oneMedication(medicine.id)!!, monday, null))
    }

    // S11, S12

    /** S11: with the kill switch on, nothing is sent and nothing deleted, and the queue waits. */
    @Test fun s11_TheKillSwitchSendsNothingAndKeepsTheQueue() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        server.syncEnabled = false
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        val requestsBefore = a.provider.requests.size

        val paused = a.synced()
        assertEquals(SyncMode.PAUSED, paused.mode)
        assertEquals(listOf("config"), a.provider.requests.drop(requestsBefore))
        assertEquals(1, a.engine.unsentCount())
        assertEquals(1, a.checkIns.all().size)

        server.syncEnabled = true
        val resumed = a.synced()
        assertEquals(SyncMode.SYNCING, resumed.mode)
        assertEquals(0, a.engine.unsentCount())
    }

    /** S11 too: an app below the server's minimum version pauses the same way. */
    @Test fun s11_AnAppBelowTheMinimumVersionPauses() = runBlocking {
        val a = phone()
        a.signIn()
        server.minAppVersion = "1.2.0"
        assertEquals(SyncMode.PAUSED, a.synced().mode)
        server.minAppVersion = "1.1.0"
        assertEquals(SyncMode.SYNCING, a.synced().mode)
    }

    /** S12 (D5): signing out with rows not yet sent waits for her to confirm losing them. */
    @Test fun s12_SigningOutWithUnsentRowsNeedsHerConfirmation() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.offline = true
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        var erased = 0

        val warned = a.engine.signOut(confirmingLoss = false) { erased += 1 }
        assertEquals(SyncEngine.SignOutResult.UnsentRows(1), warned)
        assertEquals(0, erased)
        assertEquals(SyncMode.SYNCING, a.engine.mode())

        val confirmed = a.engine.signOut(confirmingLoss = true) { erased += 1 }
        assertEquals(SyncEngine.SignOutResult.SignedOut, confirmed)
        assertEquals(1, erased)
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
    }

    @Test fun s12_SigningOutWithEverythingSentNeedsNoConfirmation() = runBlocking {
        val a = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        var erased = false
        assertEquals(SyncEngine.SignOutResult.SignedOut, a.engine.signOut(confirmingLoss = false) { erased = true })
        assertTrue(erased)
        assertEquals("safe on the server", 1, serverCounts()[RecordType.CHECK_IN]?.live)
    }

    // S14, S15, S16, S17

    /** S14: her Health Connect imports go up only once she says so, and turning that off deletes the server's copies. */
    @Test fun s14_HealthBacksUpOnlyWithHerConsentAndLeavesWhenSheWithdrawsIt() = runBlocking {
        val a = phone()
        a.signIn()
        val day = "2026-12-30"
        val start = LocalDate.parse(day).atStartOfDay(a.clock.zone()).toInstant()
        val now = a.clock.now()
        val hrvId = NaturalKeys.healthSampleId("hrv", day)
        val steps = HealthActivitySampleEntity(
            NaturalKeys.healthActivitySampleId("steps", day), start, "steps", 8000.0, account, now, now,
            syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw, dayKey = day,
        )
        a.health.sync().putSamples(listOf(HealthSampleEntity(hrvId, "hrv", start, 41.0, "ms", ownerID = account, createdAt = now, updatedAt = now, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw, dayKey = day)))
        a.health.sync().putActivity(listOf(steps))

        a.sync()
        assertTrue("nothing without her consent", server.counts(account).filter { it.table.startsWith("health") }.all { it.live == 0 })

        a.engine.setHealthUpload(true)
        a.sync()
        assertEquals(1, server.counts(account).first { it.table == RecordType.HEALTH_SAMPLE }.live)
        assertEquals(1, server.counts(account).first { it.table == RecordType.HEALTH_ACTIVITY_SAMPLE }.live)
        assertEquals(JsonValue.Str("healthConnect"), server.stored(RecordType.HEALTH_SAMPLE, account, hrvId)!!["platform"])

        // A row removed on the phone leaves the server too.
        HealthRemovals.noteActivity(a.main, listOf(steps))
        a.health.sync().deleteActivity(listOf(steps.id))
        a.sync()
        assertEquals(0, server.counts(account).first { it.table == RecordType.HEALTH_ACTIVITY_SAMPLE }.live)

        a.engine.setHealthUpload(false)
        val off = a.synced()
        assertTrue(off.healthDeletedAll)
        assertTrue(server.counts(account).filter { it.table.startsWith("health") }.all { it.live == 0 })
        assertEquals("the phone keeps its imports", 1, a.health.samples().all().size)
        assertEquals("the server has none of them now", listOf(SyncStatus.PENDING_UPLOAD.raw), a.health.samples().all().map { it.syncStatusRaw })
    }

    /** S15 (D11, newest wins, owner 31 Dec 2026): a backup restored while she syncs adds what's missing and replaces only what's older; nothing is deleted, here or elsewhere. */
    @Test fun s15_ARestoreWhileSyncingMergesNewestWins() = runBlocking {
        // The backup, made a while ago on another phone.
        val old = phone()
        val kept = UUID.randomUUID().toString().uppercase()
        val added = UUID.randomUUID().toString().uppercase()
        val replaced = UUID.randomUUID().toString().uppercase()
        val then = world.instant.minusSeconds(86_400L * 10)
        fun row(id: String, mood: Mood, energy: Int, owner: String, updated: Instant) =
            CheckInEntity(id = id, date = then, moodRaw = mood.raw, energy = energy, ownerID = owner, createdAt = then, updatedAt = updated)
        old.main.sync().putCheckIn(row(kept, Mood.LOW, 20, "local-old", then))
        old.main.sync().putCheckIn(row(added, Mood.OKAY, 40, "local-old", then))
        old.main.sync().putCheckIn(row(replaced, Mood.GREAT, 95, "local-old", world.instant.minusSeconds(60)))
        val backup = BackupService(old.main, old.health, old.clock) { "1.1.0" }.export()

        val a = phone()
        a.signIn()
        a.main.sync().putCheckIn(row(kept, Mood.GOOD, 70, account, world.instant.minusSeconds(3_600)))
        a.main.sync().putCheckIn(row(replaced, Mood.OKAY, 50, account, world.instant.minusSeconds(3_600)))
        val onlyHere = a.checkIns.create(Mood.OKAY, 55, null, emptyList(), a.clock.now())
        a.sync()

        BackupService(a.main, a.health, a.clock) { "1.1.0" }.merge(backup, account)
        a.sync()

        assertEquals("hers is newer than the file's", 70, a.checkIn(kept)!!.energy)
        assertEquals("the file's is newer", 95, a.checkIn(replaced)!!.energy)
        assertEquals("missing here, so added", 40, a.checkIn(added)!!.energy)
        assertNotNull("nothing deleted", a.checkIn(onlyHere.id))
        assertEquals(JsonValue.IntV(40), server.stored(RecordType.CHECK_IN, account, added)!!["energy"])
        assertEquals(JsonValue.IntV(95), server.stored(RecordType.CHECK_IN, account, replaced)!!["energy"])
        assertEquals(JsonValue.IntV(70), server.stored(RecordType.CHECK_IN, account, kept)!!["energy"])
        assertEquals(0, a.engine.unsentCount())
    }

    /** S16 (D10): stopping sync deletes the account and the server copy and keeps everything here. */
    @Test fun s16_StoppingSyncKeepsHerDataOnThePhone() = runBlocking {
        val a = phone()
        seed(a)
        a.signIn()
        a.sync()
        val before = a.counts()

        a.engine.stopSyncing()

        assertTrue(server.counts(account).all { it.live == 0 && it.tombstones == 0 })
        assertEquals(before, a.counts())
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
        assertNull(a.engine.accountId())
        val requests = a.provider.requests.size
        assertNull(a.sync())
        assertEquals("local-only again: no requests", requests, a.provider.requests.size)
    }

    /** S17: in local-only mode nothing that could reach a server is ever built. */
    @Test fun s17_LocalOnlyBuildsNoProviderAndMakesNoRequests() = runBlocking {
        var built = 0
        val p = phone()
        val engine = SyncEngine(p.main, p.health, { built += 1; FakeSyncProvider(server, it) }, { "1.1.0" }, p.clock)
        p.checkIns.create(Mood.OKAY, 50, null, emptyList(), p.clock.now())

        val localOnly = engine.syncNow()
        engine.chooseToSync()   // still connecting: nothing yet
        val connecting = engine.syncNow()
        engine.cancelConnecting()
        val cancelled = engine.syncNow()
        assertNull(localOnly)
        assertNull(connecting)
        assertNull(cancelled)
        assertEquals(0, built)
        assertEquals(0, engine.providersBuilt)
    }

    // S18, S19, S20

    /** S18: a medicine changed on the other phone reschedules reminders here. */
    @Test fun s18_AMedicineChangedElsewhereReschedulesRemindersHere() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val medicine = a.medications.add(draft("Magnesium"))
        a.sync()
        b.signIn()
        b.sync()
        assertEquals(true, b.outcomes.last().medicinesChanged)

        a.medications.update(medicine.id, draft("Magnesium").copy(schedule = DoseSchedule(slots = listOf(DoseSlot(weekdays = (1..7).toSet(), hour = 21)))))
        a.sync()
        val pullsBefore = b.outcomes.size
        b.sync()

        assertEquals(pullsBefore + 1, b.outcomes.size)
        assertEquals(true, b.outcomes.last().medicinesChanged)
        assertEquals(a.main.sync().oneMedication(medicine.id)!!.doseTimesJSON, b.main.sync().oneMedication(medicine.id)!!.doseTimesJSON)
        assertTrue(b.main.sync().oneMedication(medicine.id)!!.doseTimesJSON!!.contains("\"hour\":21"))
    }

    /** S19 (R2): a check-in's link to a built-in symptom points at the same built-in on the other phone (`fixtures/sync/builtin-symptom-ids.json`). */
    @Test fun s19_BuiltInSymptomLinksResolveOnTheOtherPhone() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val hotFlushes = a.main.symptoms().all().first { !it.isCustom && it.name == "Hot flushes" }
        assertEquals(SymptomCatalog.builtInId("Hot flushes"), hotFlushes.id)
        val entry = a.checkIns.create(Mood.LOW, 30, null, listOf(SymptomPick(hotFlushes.id, 3)), a.clock.now())
        a.sync()
        b.signIn()
        val report = b.synced()

        assertEquals(0, report.unlinked)
        val link = b.main.checkIns().liveLinks(entry.id).single()
        assertEquals(hotFlushes.id, link.symptomID)
        val symptom = b.main.sync().oneSymptom(link.symptomID!!)!!
        assertEquals("Hot flushes", symptom.name)
        assertFalse(symptom.isCustom)
    }

    /** Her chip choices reach the other phone's built-ins (D6). */
    @Test fun aChipMovedOnOnePhoneMovesOnTheOther() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val builtIn = a.main.symptoms().all().first { !it.isCustom && it.name == "Hot flushes" }
        a.symptoms.move(builtIn, SymptomCategory.SLEEP.raw)
        a.sync()
        b.signIn()
        b.sync()
        val onB = b.main.sync().oneSymptom(builtIn.id)!!
        assertEquals(SymptomCategory.SLEEP.raw, onB.categoryRaw)
        assertEquals("a built-in never uploads", SyncStatus.SYNCED.raw, onB.syncStatusRaw)
    }

    /** S20: signing in on a phone with its own data, to an account with data, keeps both, and a day both logged is one record with the later value. */
    @Test fun s20_HerAccountAndThisPhoneMergeWithNothingLost() = runBlocking {
        val b = phone()
        b.signIn()
        val onAccount = b.checkIns.create(Mood.OKAY, 50, "From the other phone", emptyList(), b.clock.now())
        val day = LocalDate.of(2026, 3, 2)
        b.activities.setAmount("water", day, 2.0)
        b.sync()

        val a = phone()
        val here = a.checkIns.create(Mood.GOOD, 80, "This phone", emptyList(), a.clock.now())
        a.activities.setAmount("water", day, 6.0)   // later
        a.signIn()
        val report = a.synced()
        b.sync()

        assertEquals(true, report.verified)
        assertEquals(setOf(onAccount.id, here.id), a.checkIns.all().map { it.id }.toSet())
        assertEquals(setOf(onAccount.id, here.id), b.checkIns.all().map { it.id }.toSet())
        assertEquals(listOf(6.0), a.main.activityLogs().all().map { it.amount })
        assertEquals(listOf(6.0), b.main.activityLogs().all().map { it.amount })
        assertEquals(SyncCount(1, 0), serverCounts()[RecordType.ACTIVITY_LOG])
    }

    // The engine's own rules

    /** A pull is paged at the server's max rows and gets every row. */
    @Test fun aPullIsPagedAndGetsEverything() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        repeat(11) { a.checkIns.create(Mood.OKAY, it, null, emptyList(), a.clock.now()) }
        a.sync()
        server.maxRows = 3
        b.engine.pageSize = 3
        b.signIn()
        b.sync()
        assertEquals(11, b.checkIns.all().size)
        assertEquals(4, b.provider.requests.count { it == "pull check_ins" })
    }

    /**
     * Links are pulled before what they link: when another phone uploads a check-in and its symptom
     * while this phone is between table pulls, the two arrive together, never the link alone. Pulling
     * in upload order would bring the link now and its check-in only next time, and on Android the
     * database won't hold a link without its check-in.
     */
    @Test fun aPullNeverBringsALinkWithoutItsCheckIn() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val custom = a.symptoms.findOrCreateCustom("Restless arms", SymptomCategory.BODY.raw)
        a.sync()
        b.signIn()
        b.sync()
        var written = false
        b.provider.afterPullPage = { table ->
            if (table == RecordType.CHECK_IN && !written) {
                written = true
                // Another phone uploads a check-in, then its link, as its engine sends them.
                val entry = a.checkIns.create(Mood.LOW, 20, null, listOf(SymptomPick(custom.id, 2)), a.clock.now())
                val link = a.main.checkIns().liveLinks(entry.id).single()
                server.upsert(RecordType.CHECK_IN, listOf(SyncWire.row(a.checkIn(entry.id)!!.toRemoteRecord())), account)
                server.upsert(RecordType.CHECK_IN_SYMPTOM, listOf(SyncWire.row(link.toRemoteRecord())), account)
            }
        }

        val during = b.synced()
        assertTrue(written)
        assertNull(during.failure)
        assertEquals("no link without its check-in", 0, during.unlinked)
        val next = b.synced()
        assertEquals(0, next.unlinked)
        val links = b.main.sync().pendingCheckInSymptoms(account) + b.main.checkIns().live().flatMap { b.main.checkIns().liveLinks(it.id) }
        assertEquals(1, links.size)
        assertTrue(links.all { link -> link.checkInID?.let { b.checkIn(it) } != null && link.symptomID != null })
    }

    /** A phone whose clock is far ahead doesn't win for ever: it takes the server's time. */
    @Test fun aClockFarAheadTakesTheServersTime() = runBlocking {
        val a = phone()
        a.signIn()
        val entry = a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.main.sync().putCheckIn(a.checkIn(entry.id)!!.copy(updatedAt = world.instant.plusSeconds(86_400)))
        a.sync()
        val after = a.checkIn(entry.id)!!
        assertTrue(after.updatedAt < world.instant.plusSeconds(60))
        assertEquals(SyncStatus.SYNCED.raw, after.syncStatusRaw)
    }

    /** Signing in moves her rows to the account but leaves built-ins alone, and every row is queued (R9, R14). */
    @Test fun signingInQueuesEveryRowAndKeepsItsTime() = runBlocking {
        val a = phone()
        val s = seed(a)
        markEverythingSynced(a)
        val before = a.checkIn(s.checkIn.id)!!.updatedAt
        a.signIn()
        val after = a.checkIn(s.checkIn.id)!!
        assertEquals(account, after.ownerID)
        assertEquals("R9: the time she edited it", before, after.updatedAt)
        assertEquals("R14", SyncStatus.PENDING_UPLOAD.raw, after.syncStatusRaw)
        val builtIn = a.main.sync().oneSymptom(s.builtInId)!!
        assertEquals("", builtIn.ownerID)
        assertEquals(SyncStatus.SYNCED.raw, builtIn.syncStatusRaw)
        assertEquals(account, a.main.sync().oneSymptom(s.customId)!!.ownerID)
        if (a.engine.mode() != SyncMode.UPLOADING) fail("signed in: uploading")
    }

    // Found by the P3a review (31 Dec 2026), each failing before its fix

    /**
     * A per-day record first seen here as another phone's removal comes empty (the server empties a
     * tombstone), so answering it again here must write its key's columns: an eating answer's item
     * and a dose's slot. Before the fix the answer didn't show and the server got `activity_id ""`.
     */
    @Test fun aRecordFirstPulledAsARemovalComesBackWithItsKey() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val day = LocalDate.of(2026, 12, 30)
        val medicine = a.medications.add(draft("Estradiol gel").copy(schedule = DoseSchedule(slots = listOf(DoseSlot(weekdays = (1..7).toSet(), hour = 8)))))
        val slot = a.main.sync().oneMedication(medicine.id)!!.schedule(a.clock.zone()).slots.single().id
        a.activities.setEating("eat.protein", day, true)
        a.activities.setEating("eat.protein", day, null)
        a.medications.setTaken(medicine, day, slot, true)
        a.medications.setTaken(medicine, day, slot, false)
        a.sync()
        b.signIn()
        b.sync()

        b.activities.setEating("eat.protein", day, true)
        b.medications.setTaken(b.main.sync().oneMedication(medicine.id)!!, day, slot, true)
        b.sync()

        assertEquals(listOf(1.0), b.main.activityLogs().all().filter { it.activityID == "eat.protein" && it.deletedAt == null }.map { it.amount })
        assertTrue(b.medications.isTaken(b.main.sync().oneMedication(medicine.id)!!, day, slot))
        val answer = server.stored(RecordType.ACTIVITY_LOG, account, NaturalKeys.activityLogId("eat.protein", day))!!
        assertEquals(JsonValue.Str("eat.protein"), answer["activity_id"])
        val dose = server.stored(RecordType.MEDICATION_LOG, account, NaturalKeys.medicationLogId(medicine.id, day, slot))!!
        assertEquals(JsonValue.Str(slot), dose["slot"])
    }

    /** Signing out while a pass is pulling leaves nothing of hers on the phone: the sign-out waits for the pass. */
    @Test fun signingOutDuringAPassLeavesNothingBehind() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, "Private", emptyList(), a.clock.now())
        a.sync()
        b.signIn()
        val outer = this
        var signOut: kotlinx.coroutines.Job? = null
        b.provider.afterPullPage = { table ->
            if (table == RecordType.CHECK_IN && signOut == null) {
                signOut = outer.launch { b.engine.signOut(confirmingLoss = true) { kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { b.main.clearAllTables() } } }
                // The network is slow: the sign-out has time to finish here unless it waits for the pass.
                kotlinx.coroutines.withTimeoutOrNull(2_000) { signOut!!.join() }
            }
        }
        b.sync()
        signOut!!.join()

        assertEquals(emptyList<CheckInEntity>(), b.checkIns.all())
        assertEquals(SyncMode.LOCAL_ONLY, b.engine.mode())
    }

    /** Turning the backup back on before a sync keeps the deletion she asked for, so rows removed meanwhile leave the server too. */
    @Test fun turningHealthBackupOffAndOnKeepsTheDeletion() = runBlocking {
        val a = phone()
        a.signIn()
        val steps = healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        a.sync()
        assertEquals(1, server.counts(account).first { it.table == RecordType.HEALTH_ACTIVITY_SAMPLE }.live)

        a.engine.setHealthUpload(false)
        a.health.sync().deleteActivity(listOf(steps.id))   // "Remove imported Health Connect data", noted nowhere while off
        a.engine.setHealthUpload(true)
        a.sync()

        assertEquals(0, server.counts(account).first { it.table == RecordType.HEALTH_ACTIVITY_SAMPLE }.live)
    }

    /** Signing out with a health deletion still to send warns, as unsent rows do: she withdrew her consent and the server still has them. */
    @Test fun signingOutWithAHealthDeletionToSendNeedsHerConfirmation() = runBlocking {
        val a = phone()
        a.signIn()
        healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        a.sync()
        a.engine.setHealthUpload(false)

        assertEquals(SyncEngine.SignOutResult.UnsentRows(1), a.engine.signOut(confirmingLoss = false) {})
    }

    /** A removal noted while the pass's deletions are on their way isn't lost when the pass clears what it sent. */
    @Test fun aHealthRemovalDuringTheDeletionsIsKept() = runBlocking {
        val a = phone()
        a.signIn()
        val steps = healthRow(a, "steps")
        val water = healthRow(a, "flightsClimbed")
        a.engine.setHealthUpload(true)
        a.sync()
        HealthRemovals.noteActivity(a.main, listOf(steps))
        a.health.sync().deleteActivity(listOf(steps.id))
        var removed = false
        a.provider.duringHealthDelete = {
            if (!removed) {
                removed = true
                HealthRemovals.noteActivity(a.main, listOf(water))
                a.health.sync().deleteActivity(listOf(water.id))
            }
        }
        a.sync()
        a.sync()

        assertTrue(removed)
        assertEquals(0, server.counts(account).first { it.table == RecordType.HEALTH_ACTIVITY_SAMPLE }.live)
    }

    /** An account id given in upper case (supabase-swift's `UUID.uuidString`) works like the server's lower case. */
    @Test fun anUpperCaseAccountIdStillSyncs() = runBlocking {
        val a = phone()
        a.signIn(account.uppercase())
        val entry = a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        assertEquals(true, a.synced().verified)
        a.checkIns.update(entry.id, Mood.GOOD, 80, null, emptyList())
        assertEquals(1, a.engine.unsentCount())
        a.sync()
        assertEquals(JsonValue.IntV(80), server.stored(RecordType.CHECK_IN, account, entry.id)!!["energy"])
        assertEquals(0, a.engine.unsentCount())
    }

    /**
     * A check-in and its symptom saved while check-ins are being sent go up together on the next pass.
     * Before the fix the link went up in the same pass without its check-in, and the other phone,
     * whose database won't hold a link without its check-in, never got it.
     */
    @Test fun aCheckInSavedDuringThePushGoesUpWithItsLinks() = runBlocking {
        val a = phone()
        val b = phone()
        val custom = a.symptoms.findOrCreateCustom("Restless arms", SymptomCategory.BODY.raw)
        a.signIn()
        a.sync()
        b.signIn()
        b.sync()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        var saved: CheckInEntity? = null
        a.provider.duringPush = {
            if (saved == null && a.provider.requests.last() == "push check_ins") {
                saved = a.checkIns.create(Mood.LOW, 20, null, listOf(SymptomPick(custom.id, 2)), a.clock.now())
            }
        }
        a.sync()
        val between = b.synced()
        a.sync()
        val after = b.synced()

        assertEquals(0, between.unlinked)
        assertEquals(0, after.unlinked)
        assertEquals(listOf(custom.id), b.main.checkIns().liveLinks(saved!!.id).map { it.symptomID })
    }

    // Found by the re-review of the iOS fixes (31 Dec 2026), each failing before its fix

    /**
     * Turning the backup off and on again while an upload is on its way keeps her backup: the batch
     * isn't marked sent, the deletion she asked for runs, and everything goes up again. Before the
     * fix the batch was marked sent and the kept deletion then emptied the server.
     */
    @Test fun switchingHealthBackupOffAndOnDuringAnUploadKeepsHerBackup() = runBlocking {
        val a = phone()
        a.signIn()
        healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        var switched = false
        a.provider.duringHealthPush = {
            if (!switched) {
                switched = true
                a.engine.setHealthUpload(false)
                a.engine.setHealthUpload(true)
            }
        }
        assertEquals("the batch on its way isn't marked sent", 0, a.synced().healthPushed)
        a.sync()
        a.sync()

        assertTrue(switched)
        assertEquals(1, server.counts(account).first { it.table == RecordType.HEALTH_ACTIVITY_SAMPLE }.live)
        assertEquals(0, a.engine.unsentCount())
    }

    /** Turning the backup off while an upload is on its way stops it: nothing more goes up, and the deletion runs before the pass ends. */
    @Test fun withdrawingHealthConsentDuringAnUploadStopsIt() = runBlocking {
        val a = phone()
        a.signIn()
        val day = "2026-12-30"
        val now = a.clock.now()
        a.health.sync().putSamples(listOf(HealthSampleEntity(
            NaturalKeys.healthSampleId("hrv", day), "hrv", LocalDate.parse(day).atStartOfDay(a.clock.zone()).toInstant(), 41.0, "ms",
            ownerID = account, createdAt = now, updatedAt = now, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw, dayKey = day,
        )))
        healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        var withdrawn = false
        a.provider.duringHealthPush = {
            if (!withdrawn) {
                withdrawn = true
                a.engine.setHealthUpload(false)
            }
        }
        a.sync()

        assertTrue(withdrawn)
        assertFalse("nothing more goes up", "push ${RecordType.HEALTH_ACTIVITY_SAMPLE}" in a.provider.requests)
        assertTrue(server.counts(account).filter { it.table.startsWith("health") }.all { it.live == 0 })
        assertEquals(0, a.engine.unsentCount())
    }

    /**
     * A health row removed and imported again while its deletion waited (the same key, so the same
     * id) goes up again after the deletion. Before the fix the deletion took the new copy off the
     * server while the phone said it was sent.
     */
    @Test fun aHealthRowImportedAgainDuringItsDeletionGoesUpAgain() = runBlocking {
        val a = phone()
        a.signIn()
        val day = "2026-12-30"
        val now = a.clock.now()
        a.health.sync().putSamples(listOf(HealthSampleEntity(
            NaturalKeys.healthSampleId("hrv", day), "hrv", LocalDate.parse(day).atStartOfDay(a.clock.zone()).toInstant(), 41.0, "ms",
            ownerID = account, createdAt = now, updatedAt = now, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw, dayKey = day,
        )))
        val steps = healthRow(a, "steps")
        a.engine.setHealthUpload(true)
        var reimported = false
        a.provider.duringHealthPush = {
            if (!reimported) {
                reimported = true
                HealthRemovals.noteActivity(a.main, listOf(steps))
                a.health.sync().deleteActivity(listOf(steps.id))
                a.health.sync().putActivity(listOf(steps.copy(amount = 120.0, updatedAt = a.clock.now())))
            }
        }
        a.sync()
        a.sync()
        a.sync()

        assertTrue(reimported)
        assertEquals(1, server.counts(account).first { it.table == RecordType.HEALTH_ACTIVITY_SAMPLE }.live)
        assertEquals(0, a.engine.unsentCount())
    }

    // Found by the P3b review (31 Dec 2026), each failing before its fix

    /**
     * A symptom she took off a check-in (or a check-in she deleted) on one phone reaches the other
     * as an empty tombstone with no check-in. Before the fix Android couldn't store it, so its counts
     * never matched the server's and it stayed "backing up" for good.
     */
    @Test fun aRemovedLinkFirstSeenOnAnotherPhoneStillMatches() = runBlocking {
        val a = phone()
        val builtIn = a.main.symptoms().all().first { !it.isCustom && it.name == "Hot flushes" }
        val entry = a.checkIns.create(Mood.LOW, 30, null, listOf(SymptomPick(builtIn.id, 2)), a.clock.now())
        a.checkIns.update(entry.id, Mood.LOW, 30, null, emptyList())
        val gone = a.checkIns.create(Mood.OKAY, 50, null, listOf(SymptomPick(builtIn.id, 1)), a.clock.now())
        a.checkIns.delete(gone.id)
        a.signIn()
        a.sync()
        assertEquals(SyncCount(0, 2), serverCounts()[RecordType.CHECK_IN_SYMPTOM])

        val b = phone()
        b.signIn()
        val first = b.synced()
        assertEquals(true, first.verified)
        assertEquals(SyncMode.SYNCING, b.engine.mode())
        assertEquals(SyncCount(0, 2), b.counts()[RecordType.CHECK_IN_SYMPTOM])
        assertTrue(b.main.checkIns().live().flatMap { b.main.checkIns().liveLinks(it.id) }.isEmpty())
    }

    /**
     * A write that read the owner while she was signing in, and saved just after her rows moved to
     * her account, still uploads. Before the fix it kept this phone's id: never sent, not counted as
     * unsent, and she showed as backed up.
     */
    @Test fun aWriteThatOverlapsSignInStillUploads() = runBlocking {
        val a = phone()
        a.engine.chooseToSync()
        var raced = false
        val racing = CheckInRepository(a.main.checkIns(), {
            val owner = a.engine.accountId() ?: "local-phone"
            if (!raced) {
                raced = true
                a.engine.signedIn(account)   // she finishes signing in while this write is under way
            }
            owner
        }, a.clock)
        val entry = racing.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        assertEquals("local-phone", a.checkIn(entry.id)!!.ownerID)

        val report = a.synced()
        assertEquals(true, report.verified)
        assertEquals(account, a.checkIn(entry.id)!!.ownerID)
        assertEquals(SyncCount(1, 0), serverCounts()[RecordType.CHECK_IN])
        assertEquals(0, a.engine.unsentCount())
    }

    /**
     * A row the server dropped for a newer copy, whose fetch was cut off, still comes back. Before
     * the fix it was marked synced before the fetch, so the phone kept its older copy for good.
     */
    @Test fun aDroppedRowWhoseFetchIsCutOffComesBack() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val entry = a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        b.signIn()
        b.sync()
        b.checkIns.update(entry.id, Mood.GOOD, 80, null, emptyList())
        b.sync()
        a.sync()   // A has B's 80, and its cursor is past it
        val older = b.checkIn(entry.id)!!.updatedAt.minusSeconds(60)
        a.main.sync().putCheckIn(a.checkIn(entry.id)!!.copy(energy = 30, updatedAt = older, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw))

        a.provider.requestsLeft = 2   // config and the push; the fetch of the server's copy is cut off
        assertNotNull(a.synced().failure)
        a.provider.requestsLeft = null
        a.sync()

        assertEquals(80, a.checkIn(entry.id)!!.energy)
        assertEquals(SyncStatus.SYNCED.raw, a.checkIn(entry.id)!!.syncStatusRaw)
    }

    /**
     * A health row restored from an older backup (a random id, no day yet) waits for the launch step
     * to key it. Before the fix it went up with an empty day, which the server refuses, and every pass
     * failed until the app was opened again.
     */
    @Test fun aRestoredHealthRowWaitsForItsKey() = runBlocking {
        val a = phone()
        a.signIn()
        val now = a.clock.now()
        val start = LocalDate.of(2026, 12, 30).atStartOfDay(a.clock.zone()).toInstant()
        a.health.sync().putSamples(listOf(HealthSampleEntity(
            "1D5A0000-0000-4000-8000-0000000000AA", "hrv", start, 41.0, "ms", ownerID = account, createdAt = now, updatedAt = now,
            syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw,
        )))
        a.engine.setHealthUpload(true)
        val waiting = a.synced()
        assertNull(waiting.failure)
        assertEquals(0, server.counts(account).first { it.table == RecordType.HEALTH_SAMPLE }.live)

        com.therecalibrationyears.keel.data.sync.HealthKeys.giveRowsTheirKeys(a.health, a.clock.zone())
        a.sync()
        assertEquals(1, server.counts(account).first { it.table == RecordType.HEALTH_SAMPLE }.live)
        assertNotNull(server.stored(RecordType.HEALTH_SAMPLE, account, NaturalKeys.healthSampleId("hrv", "2026-12-30")))
    }

    // Found by the P3c provider review, its re-review and the second P3b review (1 Jan 2027), each failing before its fix

    /** The engine's view as the screen gets it. */
    private suspend fun Phone.state() = engine.observeState().first()

    /**
     * Port of testALostReplyToStopSyncingIsFinishedOnRetry: a lost reply after the server deleted the
     * account is finished by the retry, though her session is gone: the server says from the ticket
     * that the account is gone.
     */
    @Test fun aLostReplyToStopSyncingIsFinishedOnRetry() = runBlocking {
        val a = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        a.provider.afterDeleteAccount = {
            a.provider.afterDeleteAccount = null
            throw SyncError.Offline()   // the server deleted it; the reply never came
        }
        try {
            a.engine.stopSyncing()
            fail("the reply was lost")
        } catch (e: SyncError.Offline) {
        }
        assertTrue(server.counts(account).all { it.live == 0 && it.tombstones == 0 })
        assertEquals(SyncMode.SYNCING, a.engine.mode())
        assertTrue("Back up and sync says so, and signing out warns her", a.state().deletionPending)
        assertNull("nothing more goes up to an account she asked to delete", a.engine.syncNow())

        a.provider.signedOut = true   // the account's sessions went with it
        a.engine.stopSyncing()
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
        assertFalse(a.state().deletionPending)
        assertEquals(1, a.checkIns.all().size)
    }

    /**
     * Port of testADeadSessionAfterAnUnansweredRequestIsNotTakenAsDeleted (the re-review's finding): a
     * session that's gone after an unanswered request is not proof the account was deleted. Before
     * the fix the phone left sync, and Delete account erased it, with the account untouched.
     */
    @Test fun aDeadSessionAfterAnUnansweredRequestIsNotTakenAsDeleted() = runBlocking {
        val a = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        a.provider.offline = true   // the first request never leaves the phone
        try {
            a.engine.deleteAccount { fail("nothing may be erased") }
            fail("offline")
        } catch (e: SyncError.Offline) {
        }
        assertTrue(a.state().deletionPending)
        a.provider.offline = false
        a.provider.signedOut = true   // later her session is gone, the account untouched
        try {
            a.engine.deleteAccount { fail("nothing may be erased") }
            fail("the account is still there")
        } catch (e: SyncError.SignedOut) {
        }
        assertEquals(SyncMode.SYNCING, a.engine.mode())
        assertFalse(a.state().deletionPending)
        assertTrue(a.state().needsSignIn)
        assertEquals(1, server.counts(account).first { it.table == RecordType.CHECK_IN }.live)
        assertEquals(1, a.checkIns.all().size)
    }

    /** Port of testAskingAboutTheTicketOfflineKeepsIt. */
    @Test fun askingAboutTheTicketOfflineKeepsIt() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.offline = true
        runCatching { a.engine.stopSyncing() }
        a.provider.signedOut = true   // and still no connection for the question
        try {
            a.engine.stopSyncing()
            fail("offline")
        } catch (e: SyncError.Offline) {
        }
        assertTrue(a.state().deletionPending)
        assertEquals(SyncMode.SYNCING, a.engine.mode())
    }

    /** Port of testARefusedDeletionForgetsTheTicket. */
    @Test fun aRefusedDeletionForgetsTheTicket() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.requestsLeft = 0
        runCatching { a.engine.stopSyncing() }
        assertTrue(a.state().deletionPending)
        a.provider.requestsLeft = null
        a.provider.refuseDeletion = true
        try {
            a.engine.stopSyncing()
            fail("refused")
        } catch (e: SyncError.Refused) {
        }
        assertFalse(a.state().deletionPending)
        assertNotNull("passes run again", a.engine.syncNow())
    }

    /** Port of testDeleteAccountAfterALostReplyErasesOnceTheServerSaysSo. */
    @Test fun deleteAccountAfterALostReplyErasesOnceTheServerSaysSo() = runBlocking {
        val a = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        a.provider.afterDeleteAccount = {
            a.provider.afterDeleteAccount = null
            throw SyncError.Offline()
        }
        var erased = 0
        runCatching { a.engine.deleteAccount { erased += 1 } }
        assertEquals(0, erased)
        a.provider.signedOut = true
        a.engine.deleteAccount { erased += 1 }
        assertEquals(1, erased)
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
    }

    // Found by the third review (1 Jan 2027)

    /** Port of testALostReplyThenNotDeletedAsksHerToSignIn. */
    @Test fun aLostReplyThenNotDeletedAsksHerToSignIn() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.loseReplyAfterRecording = true
        runCatching { a.engine.stopSyncing() }
        assertTrue(a.state().deletionPending)
        a.provider.loseReplyAfterRecording = false
        a.provider.signedOut = true
        try {
            a.engine.stopSyncing()
            fail("not deleted")
        } catch (e: SyncError.SignedOut) {
        }
        assertFalse(a.state().deletionPending)
        assertTrue(a.state().needsSignIn)
        assertEquals(SyncMode.SYNCING, a.engine.mode())
    }

    /** Port of testAStatusThatIsntAnAnswerKeepsTheTicket. */
    @Test fun aStatusThatIsntAnAnswerKeepsTheTicket() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.offline = true
        runCatching { a.engine.stopSyncing() }
        a.provider.offline = false
        a.provider.signedOut = true
        a.provider.statusFails = true
        try {
            a.engine.stopSyncing()
            fail("no answer")
        } catch (e: SyncError.Offline) {
        }
        assertTrue(a.state().deletionPending)
    }

    /** Port of testKeepingTheAccountResumesBackups. */
    @Test fun keepingTheAccountResumesBackups() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.offline = true
        runCatching { a.engine.stopSyncing() }
        try {
            a.engine.keepAccount()
            fail("offline")
        } catch (e: SyncError.Offline) {
        }
        assertTrue("no answer changes nothing", a.state().deletionPending)
        a.provider.offline = false
        assertFalse(a.engine.keepAccount())
        assertFalse(a.state().deletionPending)
        assertNotNull(a.engine.syncNow())
    }

    /** Port of testKeepingAnAccountAlreadyDeletedLeavesKeepingEverything. */
    @Test fun keepingAnAccountAlreadyDeletedLeavesKeepingEverything() = runBlocking {
        val a = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        a.provider.afterDeleteAccount = {
            a.provider.afterDeleteAccount = null
            throw SyncError.Offline()
        }
        runCatching { a.engine.deleteAccount { fail("nothing erased") } }
        assertTrue(a.engine.keepAccount())
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
        assertEquals(1, a.checkIns.all().size)
    }

    /** Port of testAPhoneThatCantReachItsAccountCanStopSyncingKeepingEverything (the review's finding). */
    @Test fun aPhoneThatCantReachItsAccountCanStopSyncingKeepingEverything() = runBlocking {
        val a = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        try {
            a.engine.leaveWithoutAccount()
            fail("only when her session is gone")
        } catch (e: SyncError.Refused) {
        }
        server.deleteAccount(account)   // from her other phone
        a.provider.signedOut = true
        a.sync()
        assertTrue(a.state().needsSignIn)
        a.engine.leaveWithoutAccount()
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
        assertEquals(1, a.checkIns.all().size)
    }

    // Found by the fourth review (1 Jan 2027)

    /** Port of testAPendingDeletionKeepsTheTicket. */
    @Test fun aPendingDeletionKeepsTheTicket() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.loseReplyAfterRecording = true
        runCatching { a.engine.stopSyncing() }
        a.provider.loseReplyAfterRecording = false
        a.provider.signedOut = true
        a.provider.statusPending = true
        try {
            a.engine.stopSyncing()
            fail("pending")
        } catch (e: SyncError.NotSettled) {
        }
        assertTrue(a.state().deletionPending)
        try {
            a.engine.keepAccount()
            fail("pending")
        } catch (e: SyncError.NotSettled) {
        }
        assertTrue("Keep my account doesn't forget a deletion that may still happen", a.state().deletionPending)
    }

    /** Port of testASecondLeavingActionIsRefusedWhileTheFirstRuns (the sixth review: Android queued it). */
    @Test fun aSecondLeavingActionIsRefusedWhileTheFirstRuns() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        var second: Throwable? = null
        var leavingMeanwhile = false
        a.provider.afterDeleteAccount = {
            a.provider.afterDeleteAccount = null
            leavingMeanwhile = a.state().leaving
            // Bounded: queued behind the first (the old behaviour) it would wait for ever.
            second = runCatching { withTimeout(2_000) { a.engine.keepAccount() } }.exceptionOrNull()
        }
        assertFalse(a.state().leaving)
        a.engine.stopSyncing()
        assertTrue("a screen sees it's under way", leavingMeanwhile)
        assertFalse("and that it's over", a.state().leaving)
        assertTrue("$second", second is SyncError.AlreadyLeaving)
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
    }

    /** Port of testAnUntickStaysWhenTheOtherPhoneAutoLogsBeforePulling (the seventh review's finding). */
    @Test fun anUntickStaysWhenTheOtherPhoneAutoLogsBeforePulling() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        b.signIn()
        val medicine = a.medications.add(
            TreatmentDraft(
                name = "Estradiol gel", kind = TreatmentKind.SUPPLEMENT, autoLogDoses = true,
                schedule = DoseSchedule(slots = listOf(DoseSlot(weekdays = (1..7).toSet(), hour = 0))),
            ),
        )
        a.sync()
        b.sync()
        val today = a.clock.now().atZone(a.clock.zone()).toLocalDate()
        assertEquals(1, a.medications.autoLogTodaysDueDoses().size)
        a.medications.clearTaken(medicine, today)   // she unticks it on A
        a.sync()
        val onB = b.medications.active().single()
        assertEquals("B hasn't pulled it yet", 1, b.medications.autoLogTodaysDueDoses().size)
        b.sync()
        a.sync()
        val slot = medicine.schedule(a.clock.zone()).slots.single().id
        assertFalse("A: it stays unticked", a.medications.isTaken(medicine, today, slot))
        assertFalse("B: so does it there", b.medications.isTaken(onB, today, slot))
    }

    /** Port of testKeepingWithNothingPendingMakesNoClaim. */
    @Test fun keepingWithNothingPendingMakesNoClaim() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        try {
            a.engine.keepAccount()
            fail("nothing to keep")
        } catch (e: SyncError.NothingPending) {
        }
    }

    /** Port of testLeavingWithoutTheAccountWaitsForAPendingDeletion. */
    @Test fun leavingWithoutTheAccountWaitsForAPendingDeletion() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.signedOut = true
        a.sync()
        assertTrue(a.state().needsSignIn)
        a.provider.signedOut = false
        a.provider.offline = true
        runCatching { a.engine.stopSyncing() }
        assertTrue(a.state().deletionPending)
        try {
            a.engine.leaveWithoutAccount()
            fail("the deletion she asked for may have happened")
        } catch (e: SyncError.Refused) {
        }
    }

    /** Port of testAQueuedHealthDeletionIsKnown. */
    @Test fun aQueuedHealthDeletionIsKnown() = runBlocking {
        val a = phone()
        a.signIn()
        a.engine.setHealthUpload(true)
        a.sync()
        assertFalse(a.state().healthDeletionQueued)
        a.engine.setHealthUpload(false)
        assertTrue(a.state().healthDeletionQueued)
    }

    /** Port of testStopSyncingThatNeverReachedTheServerIsNotTakenAsDone. */
    @Test fun stopSyncingThatNeverReachedTheServerIsNotTakenAsDone() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.signedOut = true
        repeat(2) {
            try {
                a.engine.stopSyncing()
                fail("nothing was sent")
            } catch (e: SyncError.SignedOut) {
            }
        }
        assertEquals(SyncMode.SYNCING, a.engine.mode())
        assertTrue(a.state().needsSignIn)
    }

    /** Port of testALostSessionAsksHerToSignInAgain. */
    @Test fun aLostSessionAsksHerToSignInAgain() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.signedOut = true
        a.sync()
        assertTrue(a.state().needsSignIn)
        try {
            a.engine.sessionRenewed("0b0b0b0b-0000-4000-8000-000000000001")
            fail("another account")
        } catch (e: SyncError.Refused) {
        }
        assertTrue(a.state().needsSignIn)
        a.engine.sessionRenewed(account.uppercase())
        assertFalse(a.state().needsSignIn)
        a.provider.signedOut = false
        a.sync()
        assertFalse(a.state().needsSignIn)
    }

    /** Port of testAPendingDeletionIsNotCountedAsUnsentChanges. */
    @Test fun aPendingDeletionIsNotCountedAsUnsentChanges() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.offline = true
        runCatching { a.engine.stopSyncing() }
        assertTrue(a.state().deletionPending)
        assertEquals(0, a.engine.unsentCount())
    }

    /** A health row imported while she was signing in, under this phone's id, still goes up. */
    @Test fun aHealthRowImportedDuringSignInStillUploads() = runBlocking {
        val a = phone()
        a.signIn()
        a.engine.setHealthUpload(true)
        val day = "2026-12-30"
        val now = a.clock.now()
        a.health.sync().putActivity(listOf(HealthActivitySampleEntity(
            NaturalKeys.healthActivitySampleId("steps", day), LocalDate.parse(day).atStartOfDay(a.clock.zone()).toInstant(), "steps", 900.0,
            "local-phone", now, now, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw, dayKey = day,
        )))
        a.sync()
        assertEquals(1, server.counts(account).first { it.table == RecordType.HEALTH_ACTIVITY_SAMPLE }.live)
    }

    /** Port of testAScreenHearsTheModeChangeOnAFreshInstall: with no device record yet, a screen still hears every change. */
    @Test fun aScreenHearsTheModeChangeOnAFreshInstall() = runBlocking {
        val a = phone()
        val heard = java.util.Collections.synchronizedList(mutableListOf<SyncMode>())
        val watching = launch(Dispatchers.Default) { a.engine.observeState().collect { heard += it.mode } }
        suspend fun hears(mode: SyncMode) = withTimeout(5_000) { while (heard.lastOrNull() != mode) delay(10) }
        hears(SyncMode.LOCAL_ONLY)
        a.engine.chooseToSync()
        hears(SyncMode.CONNECTING)
        a.engine.signedIn(account)
        hears(SyncMode.UPLOADING)
        a.engine.setHealthUpload(true)
        withTimeout(5_000) { while (a.engine.observeState().first().healthUploadOn != true) delay(10) }
        watching.cancel()
    }

    /** A health row with its day but not on its key's id (a random id) waits; only keyed rows go up. */
    @Test fun aHealthRowOffItsKeyWaitsEvenWithItsDay() = runBlocking {
        val a = phone()
        a.signIn()
        val now = a.clock.now()
        val day = "2026-12-30"
        a.health.sync().putSamples(listOf(HealthSampleEntity(
            "1D5A0000-0000-4000-8000-0000000000BB", "hrv", LocalDate.parse(day).atStartOfDay(a.clock.zone()).toInstant(), 41.0, "ms",
            ownerID = account, createdAt = now, updatedAt = now, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw, dayKey = day,
        )))
        a.engine.setHealthUpload(true)
        assertNull(a.synced().failure)
        assertEquals(0, server.counts(account).first { it.table == RecordType.HEALTH_SAMPLE }.live)
    }

    private suspend fun healthRow(p: Phone, activityId: String): HealthActivitySampleEntity {
        val day = "2026-12-30"
        val now = p.clock.now()
        val row = HealthActivitySampleEntity(
            NaturalKeys.healthActivitySampleId(activityId, day), LocalDate.parse(day).atStartOfDay(p.clock.zone()).toInstant(), activityId, 100.0,
            account, now, now, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw, dayKey = day,
        )
        p.health.sync().putActivity(listOf(row))
        return row
    }
}
