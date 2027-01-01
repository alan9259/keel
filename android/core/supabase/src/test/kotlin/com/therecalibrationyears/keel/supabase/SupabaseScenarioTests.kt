package com.therecalibrationyears.keel.supabase

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import com.therecalibrationyears.keel.data.ActivityRepository
import com.therecalibrationyears.keel.data.CheckInRepository
import com.therecalibrationyears.keel.data.CycleRepository
import com.therecalibrationyears.keel.data.DeviceContext
import com.therecalibrationyears.keel.data.MedicationRepository
import com.therecalibrationyears.keel.data.SettingsStore
import com.therecalibrationyears.keel.data.SymptomPick
import com.therecalibrationyears.keel.data.SymptomRepository
import com.therecalibrationyears.keel.data.UserRepository
import com.therecalibrationyears.keel.data.db.CheckInEntity
import com.therecalibrationyears.keel.data.db.HealthActivitySampleEntity
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.sync.HealthRemovals
import com.therecalibrationyears.keel.data.sync.RemoteApplier
import com.therecalibrationyears.keel.data.sync.SyncEngine
import com.therecalibrationyears.keel.data.sync.SyncReport
import com.therecalibrationyears.keel.domain.FlowLevel
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.domain.SymptomCategory
import com.therecalibrationyears.keel.domain.SyncStatus
import com.therecalibrationyears.keel.domain.TreatmentDraft
import com.therecalibrationyears.keel.domain.TreatmentKind
import com.therecalibrationyears.keel.sync.RecordType
import com.therecalibrationyears.keel.sync.RemoteRecord
import com.therecalibrationyears.keel.sync.SyncConfig
import com.therecalibrationyears.keel.sync.SyncCount
import com.therecalibrationyears.keel.sync.SyncError
import com.therecalibrationyears.keel.sync.DeletionTicket
import com.therecalibrationyears.keel.sync.DeletionStatus
import com.therecalibrationyears.keel.sync.SyncMode
import com.therecalibrationyears.keel.sync.SyncProvider
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The sync scenarios through the real Supabase provider against the dev project (plan P3c, gate;
 * port of KeelTests/SupabaseScenarioTests.swift). They run only when given test accounts
 * (`tools/sync/dev_integration.sh android`, which makes them already confirmed, one per test, turns
 * sync on for the run, then deletes them and puts the kill switch back), so the normal suite stays
 * offline. Each test signs in to its own empty account; its phones share that session.
 *
 * S11 (the kill switch) isn't here: the switch is the whole project's, so the script owns it.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SupabaseScenarioTests {
    @get:Rule val tmp = TemporaryFolder()

    private data class Account(val email: String, val password: String, val id: String)

    companion object {
        private const val DEV_URL = "https://fvhivsajpszuoxhatquy.supabase.co"
        private const val DEV_KEY = "sb_publishable_F-zvynoPCzCAAf2yHzu4lQ_dCq-3DsU" // publishable: made to ship in apps

        private val accounts: List<Account>? by lazy {
            val path = System.getProperty("keel.devAccounts").orEmpty()
            if (path.isEmpty()) return@lazy null
            Json.parseToJsonElement(File(path).readText()).jsonArray.map {
                val o = it.jsonObject
                Account(o.getValue("email").jsonPrimitive.content, o.getValue("password").jsonPrimitive.content, o.getValue("id").jsonPrimitive.content)
            }
        }
        private val taken = AtomicInteger()
    }

    private lateinit var backend: SupabaseBackend
    private lateinit var account: String
    private lateinit var credentials: Account
    /** The server, read as her account. */
    private lateinit var server: SupabaseSyncProvider
    private val phones = mutableListOf<Phone>()

    @Before fun setUp() = runBlocking {
        val all = accounts
        assumeTrue("needs the dev project: tools/sync/dev_integration.sh android", all != null)
        val mine = all!!.getOrNull(taken.getAndIncrement()) ?: return@runBlocking assumeTrue("not enough test accounts", false)
        backend = SupabaseBackend.inMemory(DEV_URL, DEV_KEY)
        credentials = mine
        account = SupabaseAccountProvider(backend).signIn(mine.email, mine.password)
        assertEquals(mine.id.lowercase(), account)
        server = SupabaseSyncProvider(backend)
    }

    @After fun tearDown() = phones.forEach { it.close() }

    /** The real provider with the controls the fake has built in. */
    class Controlled(private val inner: SyncProvider) : SyncProvider {
        @Volatile var offline = false
        @Volatile var requestsLeft: Int? = null
        var duringPush: (suspend () -> Unit)? = null
        var afterPullPage: (suspend (String) -> Unit)? = null
        val requests = mutableListOf<String>()

        private fun request(name: String) {
            if (offline) throw SyncError.Offline()
            requestsLeft?.let { left ->
                if (left <= 0) throw SyncError.Offline()
                requestsLeft = left - 1
            }
            synchronized(requests) { requests += name }
        }

        override suspend fun config(): SyncConfig { request("config"); return inner.config() }
        override suspend fun push(table: String, records: List<RemoteRecord>): List<RemoteRecord> {
            request("push $table")
            return inner.push(table, records).also { duringPush?.invoke() }
        }
        override suspend fun pull(table: String, after: Long, limit: Int): List<RemoteRecord> {
            request("pull $table")
            return inner.pull(table, after, limit).also { afterPullPage?.invoke(table) }
        }
        override suspend fun fetch(table: String, ids: List<String>): List<RemoteRecord> { request("fetch $table"); return inner.fetch(table, ids) }
        override suspend fun counts(): Map<String, SyncCount> { request("counts"); return inner.counts() }
        override suspend fun pushHealth(table: String, records: List<RemoteRecord>) { request("push $table"); inner.pushHealth(table, records) }
        override suspend fun deleteHealth(table: String, ids: List<String>) { request("delete $table"); inner.deleteHealth(table, ids) }
        override suspend fun deleteAllHealth() { request("delete all health"); inner.deleteAllHealth() }
        override suspend fun deleteAccount(ticket: String) { request("delete account"); inner.deleteAccount(ticket) }
        override suspend fun deletionStatus(ticket: String): DeletionStatus { request("deletion status"); return inner.deletionStatus(ticket) }
    }

    class PhoneClock(var zone: ZoneId) : KeelClock {
        override fun now(): Instant = Instant.now()
        override fun zone(): ZoneId = zone
    }

    inner class Phone(zone: ZoneId) {
        val clock = PhoneClock(zone)
        val main: MainDatabase = MainDatabase.inMemory(RuntimeEnvironment.getApplication())
        val health: HealthDatabase = HealthDatabase.inMemory(RuntimeEnvironment.getApplication())
        val provider = Controlled(SupabaseSyncProvider(backend))
        val engine = SyncEngine(main, health, { provider }, { "1.1.0" }, clock)
        val outcomes = mutableListOf<RemoteApplier.Outcome>()
        val owner: suspend () -> String = { engine.accountId() ?: "local-phone" }
        private val settings = SettingsStore(PreferenceDataStoreFactory.create(scope = CoroutineScope(Dispatchers.IO + SupervisorJob())) {
            File(tmp.newFolder(), "keel.preferences_pb")
        })
        val checkIns = CheckInRepository(main.checkIns(), owner, clock)
        val medications = MedicationRepository(main.medications(), owner, clock)
        val symptoms = SymptomRepository(main.symptoms(), main.checkIns(), settings, owner, clock)
        val users = UserRepository(main.userProfiles(), main.deviceState(), owner, clock) {
            DeviceContext("AU", "en_AU", "Australia/Sydney", "1.1.0 (8)", "Google Pixel 8", "Android 16 (API 36)")
        }
        val cycle = CycleRepository(main.cycle(), owner, clock)
        val activities = ActivityRepository(main.activityLogs(), clock, owner)

        init {
            engine.afterPull = { outcomes += it }
            runBlocking { symptoms.syncBuiltIns() }
        }

        suspend fun signIn(account: String = this@SupabaseScenarioTests.account) {
            engine.chooseToSync()
            engine.signedIn(account)
        }

        suspend fun sync(): SyncReport? = engine.syncNow()
        suspend fun synced(): SyncReport = engine.syncNow() ?: error("no pass ran") // not-copy: test
        suspend fun counts() = engine.counts(account)
        suspend fun checkIn(id: String) = main.sync().oneCheckIn(id)
        fun today(): LocalDate = clock.now().atZone(clock.zone).toLocalDate()

        fun close() {
            main.close()
            health.close()
        }
    }

    private fun phone(zone: ZoneId = ZoneId.of("Australia/Sydney")) = Phone(zone).also { phones += it }
    private suspend fun stored(table: String, id: String) = server.fetch(table, listOf(id)).firstOrNull()
    private val none = SyncCount(0, 0)
    private fun draft(name: String) = TreatmentDraft(name = name, kind = TreatmentKind.SUPPLEMENT)

    private fun markEverythingSynced(p: Phone) {
        val db = p.main.openHelper.writableDatabase
        for (t in listOf("user_profile", "check_in", "symptom", "symptom_choice", "check_in_symptom", "cycle_entry", "medication", "medication_log", "activity_log")) {
            db.execSQL("UPDATE $t SET syncStatusRaw = 'synced'") // not-copy: SQL
        }
    }

    private suspend fun seed(p: Phone) {
        val day = p.today()
        p.users.upsertProfile("Mischa", null, null)
        val custom = p.symptoms.findOrCreateCustom("Restless arms", SymptomCategory.BODY.raw)
        val builtIn = p.main.symptoms().all().first { !it.isCustom && it.name == "Hot flushes" }
        p.symptoms.move(builtIn, SymptomCategory.SLEEP.raw)
        val medicine = p.medications.add(draft("Estradiol gel"))
        p.medications.setTaken(medicine, day, null, true)
        p.checkIns.create(Mood.GOOD, 70, "Slept well", listOf(SymptomPick(custom.id, 2), SymptomPick(builtIn.id, 3)), p.clock.now())
        val deleted = p.checkIns.create(Mood.LOW, 20, null, emptyList(), p.clock.now())
        p.checkIns.delete(deleted.id)
        p.cycle.setFlow(FlowLevel.MEDIUM, day)
        p.activities.setAmount("water", day, 4.0)
    }

    // S1, S2, S3

    @Test fun s1_FirstUploadOfAFullStoreThatSaysItIsSynced() = runBlocking {
        val a = phone()
        seed(a)
        markEverythingSynced(a)
        a.signIn()
        val report = a.synced()
        assertNull(report.failure)
        assertEquals(true, report.verified)
        assertEquals(SyncMode.SYNCING, a.engine.mode())
        val there = server.counts()
        assertEquals(a.counts().filterValues { it != none }, there.filterValues { it != none })
        assertEquals(SyncCount(1, 1), there[RecordType.CHECK_IN])
        assertEquals("built-ins stay on the phone", SyncCount(1, 0), there[RecordType.SYMPTOM])
    }

    @Test fun s2_AnUploadCutOffPartWayResumesWithNoDuplicates() = runBlocking {
        val a = phone()
        repeat(7) { a.checkIns.create(Mood.OKAY, it * 10, null, emptyList(), a.clock.now()) }
        a.engine.batchSize = 2
        a.signIn()
        a.provider.requestsLeft = 4
        assertNotNull(a.synced().failure)
        val sentBefore = a.main.checkIns().live().count { it.syncStatusRaw == SyncStatus.SYNCED.raw }
        assertTrue(sentBefore in 1..6)
        a.provider.requestsLeft = null
        val resumed = a.synced()
        assertNull(resumed.failure)
        assertEquals(7 - sentBefore, resumed.pushed)
        assertEquals(SyncCount(7, 0), server.counts()[RecordType.CHECK_IN])
        assertEquals(true, resumed.verified)
    }

    @Test fun s3_OfflineEditsUploadLater() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.offline = true
        a.checkIns.create(Mood.GOOD, 60, "On the plane", emptyList(), a.clock.now())
        assertEquals("offline", a.synced().failure)
        assertEquals(1, a.engine.unsentCount())
        a.provider.offline = false
        a.sync()
        assertEquals(0, a.engine.unsentCount())
        assertEquals(SyncCount(1, 0), server.counts()[RecordType.CHECK_IN])
    }

    // S4, S5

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
        assertEquals(SyncStatus.PENDING_UPLOAD.raw, a.checkIn(entry.id)!!.syncStatusRaw)
        a.sync()
        val kept = stored(RecordType.CHECK_IN, entry.id)!!
        assertEquals(90, kept.fields["energy"]?.asInt)
        assertEquals("Changed while sending", kept.fields["notes"]?.asString)
        assertEquals(SyncStatus.SYNCED.raw, a.checkIn(entry.id)!!.syncStatusRaw)
    }

    @Test fun s5_TheLaterEditWinsOnBothPhones() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val entry = a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        b.signIn()
        b.sync()
        val now = Instant.now()
        a.main.sync().putCheckIn(a.checkIn(entry.id)!!.copy(energy = 30, updatedAt = now.plusSeconds(10), syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw))
        b.main.sync().putCheckIn(b.checkIn(entry.id)!!.copy(energy = 80, updatedAt = now.plusSeconds(20), syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw))
        b.sync()
        val report = a.synced()
        assertEquals("the real server kept B's later edit and returned nothing for A's", 1, report.dropped)
        assertEquals(80, a.checkIn(entry.id)!!.energy)
        assertEquals(80, stored(RecordType.CHECK_IN, entry.id)!!.fields["energy"]?.asInt)
    }

    @Test fun s5_AfterSigningInAnOlderCopyDoesNotWin() = runBlocking {
        val id = UUID.randomUUID().toString().uppercase()
        val backupTime = Instant.now().minusSeconds(86_400L * 30)
        fun row(owner: String, energy: Int, updated: Instant) =
            CheckInEntity(id = id, date = backupTime, moodRaw = Mood.OKAY.raw, energy = energy, ownerID = owner, createdAt = backupTime, updatedAt = updated)
        val b = phone()
        b.main.sync().putCheckIn(row("local-b", 70, Instant.now().minusSeconds(86_400)))
        b.signIn()
        b.sync()
        val a = phone()
        a.main.sync().putCheckIn(row("local-a", 20, backupTime))
        a.signIn()
        a.sync()
        assertEquals(70, a.checkIn(id)!!.energy)
        assertEquals(70, stored(RecordType.CHECK_IN, id)!!.fields["energy"]?.asInt)
    }

    // S6 to S10

    @Test fun s6_ADeleteReachesTheOtherPhoneAndEndsItsReminders() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val entry = a.checkIns.create(Mood.OKAY, 50, "Private note", emptyList(), a.clock.now())
        val medicine = a.medications.add(draft("Magnesium"))
        a.sync()
        b.signIn()
        b.sync()
        a.checkIns.delete(entry.id)
        a.medications.archive(medicine.id)
        a.sync()
        b.sync()
        assertTrue(b.checkIns.all().isEmpty())
        assertNotNull(b.checkIn(entry.id)!!.deletedAt)
        assertTrue(b.medications.active().isEmpty())
        assertTrue(medicine.id in b.outcomes.last().endedMedicines)
        val tombstone = stored(RecordType.CHECK_IN, entry.id)!!
        assertNotNull(tombstone.deletedAt)
        assertTrue("the real server empties a tombstone", tombstone.fields.isEmpty())
    }

    @Test fun s7_TheSameDoseFromTwoPhonesIsOneRow() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val medicine = a.medications.add(draft("Estradiol gel"))
        a.sync()
        b.signIn()
        b.sync()
        a.medications.setTaken(medicine, a.today(), null, true)
        b.medications.setTaken(b.main.sync().oneMedication(medicine.id)!!, b.today(), null, true)
        a.sync()
        b.sync()
        a.sync()
        assertEquals(SyncCount(1, 0), server.counts()[RecordType.MEDICATION_LOG])
        assertEquals(1, a.main.medications().allLogs().size)
        assertEquals(1, b.main.medications().allLogs().size)
    }

    @Test fun s8_ANewPhoneGetsHerRecordsAndStillAsksItsOwnQuestions() = runBlocking {
        val a = phone()
        seed(a)
        a.users.setHealthConnected(true)
        a.users.markOnboardingCompleted(a.clock.now())
        a.signIn()
        a.sync()
        val b = phone()
        b.signIn()
        assertEquals(true, b.synced().verified)
        assertEquals("Mischa", b.users.currentProfile()?.firstName)
        assertNull(b.users.onboardingCompletedAt())
        assertFalse(b.users.healthConnected())
        assertEquals(a.counts(), b.counts())
    }

    @Test fun s9_APhoneWhoseClockIsADayBehindStillGetsEverything() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        b.signIn()
        b.sync()
        val late = b.checkIns.create(Mood.LOW, 10, "Clock behind", emptyList(), b.clock.now())
        b.main.sync().putCheckIn(b.checkIn(late.id)!!.copy(updatedAt = Instant.now().minusSeconds(86_400)))
        b.sync()
        a.sync()
        assertNotNull(a.checkIn(late.id))
        assertEquals(2, a.checkIns.all().size)
    }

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
        assertEquals(listOf("2026-03-02"), b.main.medications().allLogs().map { it.day })
        assertEquals(listOf(monday.atStartOfDay(la).toInstant()), b.main.medications().allLogs().map { it.date })
        assertEquals(listOf("2026-03-02"), b.main.cycle().all().map { it.day })
        assertEquals(listOf("2026-03-02"), b.main.activityLogs().all().map { it.day })
    }

    // S12 to S16

    @Test fun s12_SigningOutWithUnsentRowsNeedsHerConfirmation() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        a.provider.offline = true
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        var erased = 0
        assertEquals(SyncEngine.SignOutResult.UnsentRows(1), a.engine.signOut(confirmingLoss = false) { erased += 1 })
        assertEquals(0, erased)
        assertEquals(SyncEngine.SignOutResult.SignedOut, a.engine.signOut(confirmingLoss = true) { erased += 1 })
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
    }

    /** D14 through the real `delete-account` function: the account and every row of it go. */
    @Test fun s13_DeletingTheAccountClearsServerAndPhone() = runBlocking {
        val a = phone()
        a.signIn()
        a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.sync()
        assertEquals(1, server.counts()[RecordType.CHECK_IN]?.live)
        val witness = signedInElsewhere()
        var erased = false
        a.engine.deleteAccount { erased = true }
        assertTrue(erased)
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
        assertNull("signed out here too", backend.accountId)
        assertTheAccountIsGone(witness)
    }

    /** Another session of the same account, still holding its token after this phone's goes. */
    private suspend fun signedInElsewhere(): SupabaseSyncProvider {
        val other = SupabaseBackend.inMemory(DEV_URL, DEV_KEY)
        SupabaseAccountProvider(other).signIn(credentials.email, credentials.password)
        return SupabaseSyncProvider(other)
    }

    /** The server deleted the account: the other session reads no rows, and the password no longer signs in. */
    private suspend fun assertTheAccountIsGone(witness: SupabaseSyncProvider) {
        runCatching { witness.counts() }.getOrNull()?.let { counts ->
            assertTrue("rows left: ${counts.filterValues { it != none }}", counts.values.all { it == none })
        }
        try {
            SupabaseAccountProvider(SupabaseBackend.inMemory(DEV_URL, DEV_KEY)).signIn(credentials.email, credentials.password)
            fail("the deleted account still signs in")
        } catch (e: SyncError.Refused) {
            // The server's answer (invalid credentials), not a lost connection.
        }
    }

    /** Asking twice is safe: a reply lost after the server deleted the account doesn't strand her. */
    @Test fun askingToDeleteTwiceIsSafe() = runBlocking {
        val again = SupabaseBackend.inMemory(DEV_URL, DEV_KEY)
        SupabaseAccountProvider(again).signIn(credentials.email, credentials.password)
        val ticket = DeletionTicket.make()
        val provider = SupabaseSyncProvider(backend)
        assertEquals("no request with it yet", DeletionStatus.UNKNOWN, provider.deletionStatus(ticket))
        provider.deleteAccount(ticket)
        // Its token is still valid for a while, as a retry's would be: an answer, not an error.
        SupabaseSyncProvider(again).deleteAccount(ticket)
        // And with no session at all, the ticket says it's done.
        assertEquals(DeletionStatus.DELETED, provider.deletionStatus(ticket))
    }

    /** A lost reply, then no session: the ticket settles it, and only because the server says so (P3c re-review). */
    @Test fun aLostReplyIsSettledByTheTicket() = runBlocking {
        val a = phone()
        a.signIn()
        a.sync()
        val ticket = DeletionTicket.make()
        SupabaseSyncProvider(backend, account).deleteAccount(ticket)
        // As if that reply was lost: the phone still has the ticket, and no session.
        a.main.deviceState().setDeletionTicket(ticket)
        a.engine.stopSyncing()
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
    }

    /** Hundreds of health deletions reach the server in requests small enough to be accepted. */
    @Test fun hundredsOfHealthDeletionsAllReachTheServer() = runBlocking {
        val a = phone()
        a.signIn()
        val first = LocalDate.of(2026, 1, 1)
        val now = Instant.now()
        val rows = (0 until 300).map { d ->
            val day = first.plusDays(d.toLong())
            HealthActivitySampleEntity(
                NaturalKeys.healthActivitySampleId("steps", day.toString()), day.atStartOfDay(a.clock.zone).toInstant(), "steps", 1000.0,
                account, now, now, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw, dayKey = day.toString(),
            )
        }
        a.health.sync().putActivity(rows)
        a.engine.setHealthUpload(true)
        a.sync()
        assertEquals(300, server.counts()[RecordType.HEALTH_ACTIVITY_SAMPLE]?.live)
        HealthRemovals.noteActivity(a.main, rows)
        a.health.sync().deleteActivity(rows.map { it.id })
        assertNull(a.synced().failure)
        assertEquals(0, server.counts()[RecordType.HEALTH_ACTIVITY_SAMPLE]?.live)
    }

    @Test fun s14_HealthBacksUpOnlyWithHerConsentAndLeavesWhenSheWithdrawsIt() = runBlocking {
        val a = phone()
        a.signIn()
        val day = a.today().toString()
        val start = a.today().atStartOfDay(a.clock.zone).toInstant()
        val now = Instant.now()
        val steps = HealthActivitySampleEntity(
            NaturalKeys.healthActivitySampleId("steps", day), start, "steps", 8000.0, account, now, now,
            syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw, dayKey = day,
        )
        a.health.sync().putActivity(listOf(steps))
        a.sync()
        assertTrue(server.counts().filterKeys { it.startsWith("health") }.values.all { it.live == 0 })
        a.engine.setHealthUpload(true)
        a.sync()
        assertEquals(1, server.counts()[RecordType.HEALTH_ACTIVITY_SAMPLE]?.live)
        assertEquals("healthConnect", server.fetch(RecordType.HEALTH_ACTIVITY_SAMPLE, listOf(steps.id)).single().fields["platform"]?.asString)

        HealthRemovals.noteActivity(a.main, listOf(steps))
        a.health.sync().deleteActivity(listOf(steps.id))
        a.sync()
        assertEquals(0, server.counts()[RecordType.HEALTH_ACTIVITY_SAMPLE]?.live)

        a.health.sync().putActivity(listOf(steps.copy(updatedAt = Instant.now())))
        a.sync()
        assertEquals(1, server.counts()[RecordType.HEALTH_ACTIVITY_SAMPLE]?.live)
        a.engine.setHealthUpload(false)
        assertTrue(a.synced().healthDeletedAll)
        assertTrue(server.counts().filterKeys { it.startsWith("health") }.values.all { it.live == 0 })
    }

    /** D10 through the real function: the account goes, the phone keeps everything. */
    @Test fun s16_StoppingSyncKeepsHerDataOnThePhone() = runBlocking {
        val a = phone()
        seed(a)
        a.signIn()
        a.sync()
        val before = a.counts()
        val witness = signedInElsewhere()
        a.engine.stopSyncing()
        assertEquals(before, a.counts())
        assertEquals(SyncMode.LOCAL_ONLY, a.engine.mode())
        assertNull(backend.accountId)
        assertTheAccountIsGone(witness)
    }

    // S18, S19, S20 and the engine's own rules

    @Test fun s19_BuiltInSymptomLinksResolveOnTheOtherPhone() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val hotFlushes = a.main.symptoms().all().first { !it.isCustom && it.name == "Hot flushes" }
        val entry = a.checkIns.create(Mood.LOW, 30, null, listOf(SymptomPick(hotFlushes.id, 3)), a.clock.now())
        a.sync()
        b.signIn()
        assertEquals(0, b.synced().unlinked)
        assertEquals(listOf(hotFlushes.id), b.main.checkIns().liveLinks(entry.id).map { it.symptomID })
    }

    /** A link removed on one phone reaches the other as an empty tombstone; the counts still match (P3b review). */
    @Test fun aRemovedLinkFirstSeenOnAnotherPhoneStillMatches() = runBlocking {
        val a = phone()
        val builtIn = a.main.symptoms().all().first { !it.isCustom && it.name == "Hot flushes" }
        val entry = a.checkIns.create(Mood.LOW, 30, null, listOf(SymptomPick(builtIn.id, 2)), a.clock.now())
        a.checkIns.update(entry.id, Mood.LOW, 30, null, emptyList())
        a.signIn()
        a.sync()
        val b = phone()
        b.signIn()
        assertEquals(true, b.synced().verified)
        assertEquals(SyncCount(0, 1), b.counts()[RecordType.CHECK_IN_SYMPTOM])
    }

    @Test fun s20_HerAccountAndThisPhoneMergeWithNothingLost() = runBlocking {
        val b = phone()
        b.signIn()
        val onAccount = b.checkIns.create(Mood.OKAY, 50, "From the other phone", emptyList(), b.clock.now())
        val day = LocalDate.of(2026, 3, 2)
        b.activities.setAmount("water", day, 2.0)
        b.sync()
        val a = phone()
        val here = a.checkIns.create(Mood.GOOD, 80, "This phone", emptyList(), a.clock.now())
        a.activities.setAmount("water", day, 6.0)
        a.signIn()
        assertEquals(true, a.synced().verified)
        b.sync()
        assertEquals(setOf(onAccount.id, here.id), b.checkIns.all().map { it.id }.toSet())
        assertEquals(listOf(6.0), b.main.activityLogs().all().map { it.amount })
    }

    @Test fun aPullIsPagedAndGetsEverything() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        repeat(11) { a.checkIns.create(Mood.OKAY, it, null, emptyList(), a.clock.now()) }
        a.sync()
        b.engine.pageSize = 3
        b.signIn()
        b.sync()
        assertEquals(11, b.checkIns.all().size)
        assertEquals(4, b.provider.requests.count { it == "pull check_ins" })
    }

    /** The real trigger caps a clock more than 5 minutes ahead at the server's time. */
    @Test fun aClockFarAheadTakesTheServersTime() = runBlocking {
        val a = phone()
        a.signIn()
        val entry = a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        a.main.sync().putCheckIn(a.checkIn(entry.id)!!.copy(updatedAt = Instant.now().plusSeconds(86_400)))
        a.sync()
        val after = a.checkIn(entry.id)!!
        assertTrue(after.updatedAt < Instant.now().plusSeconds(60))
        assertEquals(SyncStatus.SYNCED.raw, after.syncStatusRaw)
    }

    /** A record first seen as another phone's removal arrives empty from the real server; answering it again writes its key. */
    @Test fun aRecordFirstPulledAsARemovalComesBackWithItsKey() = runBlocking {
        val a = phone()
        val b = phone()
        a.signIn()
        val day = LocalDate.of(2026, 12, 30)
        a.activities.setEating("eat.protein", day, true)
        a.activities.setEating("eat.protein", day, null)
        a.sync()
        b.signIn()
        b.sync()
        b.activities.setEating("eat.protein", day, true)
        b.sync()
        val kept = stored(RecordType.ACTIVITY_LOG, NaturalKeys.activityLogId("eat.protein", day))!!
        assertEquals("eat.protein", kept.fields["activity_id"]?.asString)
        assertNull(kept.deletedAt)
    }

    @Test fun anUpperCaseAccountIdStillSyncs() = runBlocking {
        val a = phone()
        a.signIn(account.uppercase())
        val entry = a.checkIns.create(Mood.OKAY, 50, null, emptyList(), a.clock.now())
        assertEquals(true, a.synced().verified)
        a.checkIns.update(entry.id, Mood.GOOD, 80, null, emptyList())
        a.sync()
        assertEquals(80, stored(RecordType.CHECK_IN, entry.id)!!.fields["energy"]?.asInt)
    }
}
