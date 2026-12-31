package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.CheckInEntity
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.MedicationEntity
import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.data.sync.RemoteApplier
import com.therecalibrationyears.keel.data.sync.toRemoteRecord
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.Mood
import com.therecalibrationyears.keel.sync.JsonValue
import com.therecalibrationyears.keel.sync.RecordType
import com.therecalibrationyears.keel.sync.RemoteRecord
import com.therecalibrationyears.keel.sync.SyncRow
import com.therecalibrationyears.keel.sync.SyncWire
import com.therecalibrationyears.keel.sync.Uuids
import java.io.File
import java.time.Instant
import java.time.ZoneId
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Port of SyncContractTests.testHerRecordsCarryEveryColumnThroughAPullAndBack (KeelTests, P3b):
 * for every entries case in `fixtures/sync/contract/`, the writes, pulled into her records in order,
 * leave the row the server keeps, and that row sends as exactly what the server holds. A tombstone
 * keeps her copy's fields on the phone (only its envelope is compared). The rest of the contract
 * (columns, the wire, the fake server) is core/sync's `SyncContractTests`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SyncRecordContractTests {
    private val owner = "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00"
    /** The fixtures' per-day dates start their days in Sydney (13:00 UTC the day before). */
    private val sydney = object : KeelClock {
        override fun now(): Instant = Instant.parse("2026-12-31T00:00:00Z")
        override fun zone(): ZoneId = ZoneId.of("Australia/Sydney")
    }

    private data class Case(val table: String, val name: String, val writes: List<SyncRow>, val stored: SyncRow)

    private fun cases(): List<Case> {
        val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures/sync/contract").isDirectory }
        return File(root, "fixtures/sync/contract").listFiles { f -> f.extension == "json" }!!.sortedBy { it.path }.flatMap { file ->
            val obj = Json.parseToJsonElement(file.readText()).jsonObject
            if (obj["kind"]!!.jsonPrimitive.content != "entries") return@flatMap emptyList()
            val table = obj["table"]!!.jsonPrimitive.content
            obj["cases"]!!.jsonArray.map { c ->
                val case = c.jsonObject
                Case(
                    table, case["name"]!!.jsonPrimitive.content,
                    case["writes"]!!.jsonArray.map { hers(JsonValue.row(it as JsonObject)) }, hers(JsonValue.row(case["stored"] as JsonObject)),
                )
            }
        }
    }

    private fun hers(row: SyncRow): SyncRow = row.mapValues { if (it.value == JsonValue.Str("{owner}")) JsonValue.Str(owner) else it.value }

    @Test fun herRecordsCarryEveryColumnThroughAPullAndBack() = runBlocking {
        val all = cases()
        assertEquals(9, all.map { it.table }.toSet().size)
        for (c in all) {
            val db = inMemoryDatabase()
            try {
                insertWhatTheRowsPointAt(c.writes, db)
                for (write in c.writes) RemoteApplier(db, sydney).apply(listOf(SyncWire.record(write, c.table)))
                val expected = SyncWire.row(SyncWire.record(c.stored, c.table))
                val id = Uuids.canonical(c.stored["id"]!!.string!!)!!
                val record = record(db, c.table, id)
                assertNotNull("${c.table}: ${c.name}", record)
                var sent = SyncWire.row(record!!)
                var wanted = expected
                if (record.deletedAt != null) {
                    val envelope = setOf("id", "owner_id", "created_at", "updated_at", "deleted_at")
                    sent = sent.filterKeys { it in envelope }
                    wanted = wanted.filterKeys { it in envelope }
                }
                assertEquals("${c.table}: ${c.name}", wanted, sent)
            } finally {
                db.close()
            }
        }
    }

    /** The check-ins, symptoms and medicines the fixtures' links point at. */
    private suspend fun insertWhatTheRowsPointAt(rows: List<SyncRow>, db: MainDatabase) {
        val now = sydney.now()
        for (row in rows) {
            row["check_in_id"]?.string?.let(Uuids::canonical)?.let {
                db.sync().putCheckIn(CheckInEntity(id = it, date = now, moodRaw = Mood.OKAY.raw, energy = 50, ownerID = owner, createdAt = now, updatedAt = now))
            }
            row["symptom_id"]?.string?.let(Uuids::canonical)?.let {
                db.sync().putSymptom(SymptomEntity(id = it, name = "Linked $it", categoryRaw = "body", isCustom = true, ownerID = owner, createdAt = now, updatedAt = now))
            }
            row["medication_id"]?.string?.let(Uuids::canonical)?.let {
                db.sync().putMedication(MedicationEntity(id = it, name = "Linked", ownerID = owner, createdAt = now, updatedAt = now))
            }
        }
    }

    private suspend fun record(db: MainDatabase, table: String, id: String): RemoteRecord? {
        val dao = db.sync()
        return when (table) {
            RecordType.PROFILE -> dao.oneProfile(id)?.toRemoteRecord()
            RecordType.CHECK_IN -> dao.oneCheckIn(id)?.toRemoteRecord()
            RecordType.SYMPTOM -> dao.oneSymptom(id)?.toRemoteRecord()
            RecordType.SYMPTOM_CHOICE -> dao.oneSymptomChoice(id)?.toRemoteRecord()
            RecordType.CHECK_IN_SYMPTOM -> dao.oneCheckInSymptom(id)?.toRemoteRecord()
            RecordType.CYCLE_ENTRY -> dao.oneCycleEntry(id)?.toRemoteRecord()
            RecordType.MEDICATION -> dao.oneMedication(id)?.toRemoteRecord()
            RecordType.MEDICATION_LOG -> dao.oneMedicationLog(id)?.toRemoteRecord()
            RecordType.ACTIVITY_LOG -> dao.oneActivityLog(id)?.toRemoteRecord()
            else -> null
        }
    }
}
