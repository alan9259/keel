package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.DeviceStateEntity
import com.therecalibrationyears.keel.data.db.HealthActivitySampleEntity
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.HealthSampleEntity
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.sync.HealthKeys
import com.therecalibrationyears.keel.data.sync.Tables
import com.therecalibrationyears.keel.data.sync.toHealthRecord
import com.therecalibrationyears.keel.domain.FlowLevel
import com.therecalibrationyears.keel.domain.HealthSnapshot
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.domain.SyncStatus
import com.therecalibrationyears.keel.sync.HealthUploadQueue
import com.therecalibrationyears.keel.sync.JsonValue
import com.therecalibrationyears.keel.sync.RecordType
import com.therecalibrationyears.keel.sync.SyncTables
import com.therecalibrationyears.keel.sync.SyncWire
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Port of KeelTests/HealthUploadTests.swift (plan §10, P3b): Health Connect imports on their way to
 * her account: each row keyed by measure, day and platform, its day fixed as text, queued for upload
 * when it changes, and noted when it's removed, so the server's copy goes too. (The queue's JSON
 * round trip is core/sync `SyncContractTests.cursorsAndTheHealthQueueReadWhatIOSWrites`.)
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class HealthUploadTests {
    private class Phone(var zone: ZoneId = ZoneId.of("Australia/Sydney"), var now: Instant = Instant.parse("2026-03-05T01:00:00Z")) : KeelClock {
        override fun now(): Instant = now
        override fun zone(): ZoneId = zone
    }

    private val phone = Phone()
    private val main: MainDatabase = MainDatabase.inMemory(RuntimeEnvironment.getApplication())
    private val health: HealthDatabase = HealthDatabase.inMemory(RuntimeEnvironment.getApplication())
    private val ingestor = HealthIngestor(health, main, { "local-phone" }, phone)
    private val monday = LocalDate.of(2026, 3, 2)

    @After fun tearDown() {
        main.close()
        health.close()
    }

    @Test fun importedRowsGetTheirKeysDayAndAPlaceInTheQueue() = runBlocking {
        ingestor.ingest(
            HealthSnapshot(
                activityAmounts = mapOf("steps" to mapOf(monday to 8123.0)),
                vitals = listOf(HealthSnapshot.VitalSeries("hrv", "ms", mapOf(monday to 41.0))),
                menstrualFlow = mapOf(monday to FlowLevel.LIGHT),
            ),
        )

        val steps = health.sync().allActivity().single()
        assertEquals("2026-03-02", steps.dayKey)
        assertEquals(NaturalKeys.healthActivitySampleId("steps", "2026-03-02"), steps.id)
        assertEquals(SyncStatus.PENDING_UPLOAD.raw, steps.syncStatusRaw)
        val hrv = health.sync().allSamples().single()
        assertEquals(NaturalKeys.healthSampleId("hrv", "2026-03-02"), hrv.id)
        assertEquals(SyncStatus.PENDING_UPLOAD.raw, hrv.syncStatusRaw)
        val flow = health.sync().allFlow().single()
        assertEquals(NaturalKeys.healthFlowSampleId("2026-03-02"), flow.id)
        assertEquals(SyncStatus.PENDING_UPLOAD.raw, flow.syncStatusRaw)

        // What goes up: the day as text and the platform, no tombstone column.
        val row = SyncWire.row(steps.toHealthRecord())
        assertEquals(JsonValue.Str("2026-03-02"), row["day"])
        assertEquals(JsonValue.Str("healthConnect"), row["platform"])
        assertFalse(row.containsKey("deleted_at"))
    }

    /** A day imported in Sydney and imported again after a flight to Los Angeles is one row: rows match by their day text, which a new time zone doesn't change. */
    @Test fun aNewTimeZoneDoesNotMakeASecondRowForADay() = runBlocking {
        ingestor.ingest(HealthSnapshot(activityAmounts = mapOf("steps" to mapOf(monday to 8123.0))))
        phone.zone = ZoneId.of("America/Los_Angeles")
        ingestor.ingest(HealthSnapshot(activityAmounts = mapOf("steps" to mapOf(monday to 9400.0))))

        val rows = health.sync().allActivity()
        assertEquals(1, rows.size)
        assertEquals(9400.0, rows.single().amount, 0.0)
    }

    /** Rows from builds up to versionCode 8 (random ids, no day text) get their day and key's id at launch; two for one key become one, the latest kept; a second run changes nothing. */
    @Test fun rowsFromEarlierBuildsGetTheirKeysAtLaunch() = runBlocking {
        val start = monday.atStartOfDay(phone.zone).toInstant()
        val older = HealthSampleEntity("1D5A0000-0000-4000-8000-000000000001", "hrv", start, 38.0, "ms", ownerID = "local-phone", createdAt = phone.now, updatedAt = phone.now.minusSeconds(3_600))
        val newer = HealthSampleEntity("1D5A0000-0000-4000-8000-000000000002", "hrv", start, 41.0, "ms", ownerID = "local-phone", createdAt = phone.now, updatedAt = phone.now)
        val steps = HealthActivitySampleEntity("1D5A0000-0000-4000-8000-000000000003", start, "steps", 8123.0, "local-phone", phone.now, phone.now)
        health.sync().putSamples(listOf(older, newer))
        health.sync().putActivity(listOf(steps))

        assertTrue(HealthKeys.giveRowsTheirKeys(health, phone.zone))

        val samples = health.sync().allSamples()
        assertEquals(listOf(41.0), samples.map { it.value })
        assertEquals(NaturalKeys.healthSampleId("hrv", "2026-03-02"), samples.single().id)
        assertEquals("2026-03-02", samples.single().dayKey)
        assertEquals(NaturalKeys.healthActivitySampleId("steps", "2026-03-02"), health.sync().allActivity().single().id)
        assertFalse(HealthKeys.giveRowsTheirKeys(health, phone.zone))
    }

    /** A removal is noted for the server only while she backs up her Health Connect imports. */
    @Test fun removalsAreNotedOnlyWhileHealthBacksUp() = runBlocking {
        val window = monday.minusDays(30)
        ingestor.ingest(HealthSnapshot(menstrualFlow = mapOf(monday to FlowLevel.LIGHT), flowWindowStart = window))
        val flowId = health.sync().allFlow().single().id
        main.deviceState().upsert(DeviceStateEntity())

        // Not backing up: Health Connect dropping the day removes it here and notes nothing.
        ingestor.ingest(HealthSnapshot(menstrualFlow = emptyMap(), flowWindowStart = window))
        assertNull(main.deviceState().get()!!.healthDeletionsJSON)

        ingestor.ingest(HealthSnapshot(menstrualFlow = mapOf(monday to FlowLevel.LIGHT), flowWindowStart = window))
        main.deviceState().setHealthUpload(true, null)
        ingestor.ingest(HealthSnapshot(menstrualFlow = emptyMap(), flowWindowStart = window))
        val queue = HealthUploadQueue.of(main.deviceState().get()!!.healthDeletionsJSON)
        assertEquals(listOf(flowId), queue.ids[RecordType.HEALTH_FLOW_SAMPLE])
        assertFalse(queue.deleteAll)
    }

    /** Removing every imported row ("Remove imported Health Connect data") while backing up queues them all for the server. */
    @Test fun removingEveryImportQueuesThemAll() = runBlocking {
        ingestor.ingest(
            HealthSnapshot(
                activityAmounts = mapOf("steps" to mapOf(monday to 8123.0)),
                vitals = listOf(HealthSnapshot.VitalSeries("hrv", "ms", mapOf(monday to 41.0))),
            ),
        )
        main.deviceState().upsert(DeviceStateEntity(healthUploadOn = true))
        ingestor.purgeAllImportedHealthData()
        val queue = HealthUploadQueue.of(main.deviceState().get()!!.healthDeletionsJSON)
        assertEquals(listOf(NaturalKeys.healthActivitySampleId("steps", "2026-03-02")), queue.ids[RecordType.HEALTH_ACTIVITY_SAMPLE])
        assertEquals(listOf(NaturalKeys.healthSampleId("hrv", "2026-03-02")), queue.ids[RecordType.HEALTH_SAMPLE])
    }

    /** Health rows never travel the entries' path: their own tables and their own records. */
    @Test fun healthRowsAreNotHerEntries() {
        assertFalse(Tables.entries.map { it.name }.any { it.startsWith("health") })
        assertEquals(SyncTables.health.map { it.name }, Tables.health.map { it.name })
    }
}
