package com.therecalibrationyears.keel.sync

import java.io.File
import java.time.Instant
import java.util.UUID
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Port of KeelTests/SyncContractTests.swift (plan §10, P3b): `fixtures/sync/contract/` lists, for
 * every server table, rows a phone sends and the row the server keeps. P2's pgTAP tests hold the
 * dev server to the same cases (supabase/tests/060_contract.sql), and the iOS suite reads them too.
 *
 * Here: the phone knows every column; it writes and reads the wire exactly; [FakeSyncServer] keeps
 * what the server keeps, so a scenario that passes on it means the same on the server. That her
 * records carry every column through a pull and back is core/data's `SyncRecordContractTests`.
 */
class SyncContractTests {
    data class Case(val name: String, val writes: List<SyncRow>, val stored: SyncRow)
    data class Fixture(val table: String, val kind: String, val cases: List<Case>)

    /** Her account id, as Supabase gives it (lower case). */
    private val owner = SyncFixtures.OWNER
    /** The fixtures' times are March 2026; the server's clock is later, as it was for pgTAP. */
    private val serverNow = Instant.ofEpochSecond(1_798_675_200)   // 2026-12-31

    private fun fixtures(): List<Fixture> = SyncFixtures.load().also {
        assertEquals(12, it.size)
        assertEquals(63, it.sumOf { f -> f.cases.size })
    }

    private fun hers(row: SyncRow) = SyncFixtures.hers(row)

    private fun id(row: SyncRow): String = row["id"]?.string?.let(Uuids::canonical) ?: error("no id") // not-copy: test

    // MARK: Columns

    @Test fun thePhoneKnowsEveryServerTableAndColumn() {
        val fixtures = fixtures()
        assertEquals(SyncTables.all.map { it.name }.toSet(), fixtures.map { it.table }.toSet())
        for (fixture in fixtures) {
            val table = SyncTables.named(fixture.table)!!
            assertEquals(fixture.table, if (table.kind == SyncTable.Kind.ENTRIES) "entries" else "health", fixture.kind)
            val expected = (listOf("id", "owner_id", "created_at", "updated_at") + table.columns.map { it.name }).toMutableSet()
            if (table.kind == SyncTable.Kind.ENTRIES) expected += "deleted_at"
            for (c in fixture.cases) for (write in c.writes) assertEquals("${fixture.table}: ${c.name}", expected, write.keys)
        }
    }

    // MARK: The wire

    /**
     * Every row a phone sends, read and written back by the phone, is exactly the row: ids in upper
     * case, timestamps to three decimals with a Z, null where there's nothing.
     */
    @Test fun thePhoneWritesTheWireExactly() {
        for (fixture in fixtures()) for (c in fixture.cases) for (write in c.writes.map(::hers)) {
            val record = SyncWire.record(write, fixture.table)
            assertEquals("${fixture.table}: ${c.name}", write, SyncWire.row(record))
        }
    }

    /**
     * What the server returns (lower-case ids, Postgres's timestamps) reads as the row the phone
     * sent: a live row comes back as the last write the server kept.
     */
    @Test fun thePhoneReadsWhatTheServerReturns() {
        for (fixture in fixtures()) for (c in fixture.cases) {
            val stored = SyncWire.record(hers(c.stored), fixture.table)
            val resent = SyncWire.row(stored)
            if (stored.deletedAt == null) {
                val kept = c.writes.map(::hers).last { it["updated_at"] == resent["updated_at"] }
                assertEquals("${fixture.table}: ${c.name}", kept, resent)
            } else {
                assertTrue("${fixture.table}: ${c.name}: a tombstone arrives empty", stored.fields.isEmpty())
            }
        }
    }

    @Test fun timesAreUTCToTheMillisecond() {
        assertEquals(1_772_600_767_891L, SyncTime.parse("2026-03-04T05:06:07.891Z"))
        assertEquals(1_772_600_767_891L, SyncTime.parse("2026-03-04T05:06:07.891+00:00"))
        assertEquals(SyncTime.parse("2026-03-05T09:00:00.120Z"), SyncTime.parse("2026-03-05T09:00:00.12+00:00"))
        assertEquals(SyncTime.parse("2026-03-01T00:00:00.000Z"), SyncTime.parse("2026-03-01T00:00:00+00:00"))
        assertEquals(1_772_600_767_891L, SyncTime.parse("2026-03-04T16:06:07.891+11:00"))
        // Postgres keeps microseconds when it prints a plain timestamptz: rounded, as timestamptz(3) does.
        assertEquals(1_772_600_767_892L, SyncTime.parse("2026-03-04T05:06:07.891500Z"))
        assertNull(SyncTime.parse("2026-03-04 05:06:07"))
        assertNull(SyncTime.parse("2026-03-04T05:06:07.891"))
        assertNull(SyncTime.parse("2026-13-04T05:06:07.891Z"))

        // A phone may keep fractions of a millisecond; it sends and compares them rounded.
        val instant = Instant.ofEpochSecond(1_772_600_767, 891_500_000)
        assertEquals("2026-03-04T05:06:07.892Z", SyncTime.phoneText(SyncTime.milliseconds(instant)))
        assertEquals("2026-03-04T05:06:07.12+00:00", SyncTime.serverText(1_772_600_767_120))
        assertEquals("2026-03-04T05:06:07+00:00", SyncTime.serverText(1_772_600_767_000))
        assertEquals("2026-03-04T05:06:07.892Z", SyncTime.phoneText(SyncTime.milliseconds(SyncTime.rounded(instant))))
        // Before 1970 too.
        assertEquals("1969-12-31T23:59:59.999Z", SyncTime.phoneText(-1))
        assertEquals(-1L, SyncTime.parse("1969-12-31T23:59:59.999Z"))
    }

    // MARK: The fake server

    /** The fake keeps what the server keeps, case by case (each write its own request, as the pgTAP test sends them). */
    @Test fun theFakeServerKeepsWhatTheServerKeeps() {
        for (fixture in fixtures()) for (c in fixture.cases) {
            val server = FakeSyncServer { serverNow }
            for (write in c.writes) server.upsert(fixture.table, listOf(hers(write)), owner)
            val stored = server.stored(fixture.table, owner, id(c.stored))?.toMutableMap()
            assertNotNull(c.name, stored)
            if (fixture.kind == "entries") {
                if (stored!!["server_seq"] !is JsonValue.IntV) fail("${fixture.table}: no server_seq")
            } else {
                assertNull(stored!!["server_seq"])
            }
            stored.remove("server_seq")
            assertEquals("${fixture.table}: ${c.name}", hers(c.stored), stored)
        }
    }

    /** What the fake returns for an upsert: the stored row, or nothing for a dropped one (the Data API's 200 and an empty list, P2). */
    @Test fun theFakeReturnsStoredRowsAndNothingForADroppedOne() {
        val fixture = fixtures().first { it.table == "check_ins" }
        val c = fixture.cases.first { it.name.startsWith("a newer change wins") }
        val server = FakeSyncServer { serverNow }
        assertEquals(1, server.upsert("check_ins", listOf(hers(c.writes[0])), owner).size)
        assertEquals(1, server.upsert("check_ins", listOf(hers(c.writes[1])), owner).size)
        assertEquals(emptyList<SyncRow>(), server.upsert("check_ins", listOf(hers(c.writes[2])), owner))
    }

    @Test fun theFakeServerKeepsEachAccountToItself() {
        val fixture = fixtures().first { it.table == "check_ins" }
        val write = hers(fixture.cases[0].writes[0])
        val server = FakeSyncServer { serverNow }
        val other = "0b0b0b0b-0000-4000-8000-000000000001"
        assertThrows(FakeSyncServer.Failure.NotAllowed::class.java) { server.upsert("check_ins", listOf(write), other) }
        server.upsert("check_ins", listOf(write), owner)
        assertEquals(emptyList<SyncRow>(), server.rows("check_ins", 0, other))
        assertEquals(1, server.rows("check_ins", 0, owner).size)
        // One request is all or nothing: a row of someone else's stops the rows before it too.
        val theirs = write + mapOf("id" to JsonValue.Str(newId()), "owner_id" to JsonValue.Str(other))
        val mine = write + ("id" to JsonValue.Str(newId()))
        assertThrows(FakeSyncServer.Failure::class.java) { server.upsert("check_ins", listOf(mine, theirs), owner) }
        assertEquals(1, server.rows("check_ins", 0, owner).size)
        // Her entries can't be deleted outright; her health rows can.
        assertThrows(FakeSyncServer.Failure.NotAllowed::class.java) { server.delete("check_ins", listOf(id(write)), owner) }
    }

    @Test fun theFakeServerCapsAClockFarAhead() {
        val fixture = fixtures().first { it.table == "check_ins" }
        val server = FakeSyncServer { serverNow }
        val ahead = hers(fixture.cases[0].writes[0]) + ("updated_at" to JsonValue.Str(SyncTime.phoneText(SyncTime.milliseconds(serverNow.plusSeconds(86_400)))))
        val stored = server.upsert("check_ins", listOf(ahead), owner).first()
        assertEquals(JsonValue.Str(SyncTime.serverText(SyncTime.milliseconds(serverNow))), stored["updated_at"])
        // Four minutes ahead is believed.
        val near = ahead + ("updated_at" to JsonValue.Str(SyncTime.phoneText(SyncTime.milliseconds(serverNow.plusSeconds(240)))))
        val believed = server.upsert("check_ins", listOf(near), owner).first()
        assertEquals(JsonValue.Str(SyncTime.serverText(SyncTime.milliseconds(serverNow.plusSeconds(240)))), believed["updated_at"])
    }

    @Test fun theFakeServerRefusesTheSameRowTwiceInOneRequest() {
        val write = hers(fixtures().first { it.table == "check_ins" }.cases[0].writes[0])
        val server = FakeSyncServer { serverNow }
        assertThrows(FakeSyncServer.Failure.Conflict::class.java) { server.upsert("check_ins", listOf(write, write), owner) }
    }

    @Test fun theFakeServerKeepsOneProfilePerAccount() {
        val fixture = fixtures().first { it.table == "profiles" }
        val server = FakeSyncServer { serverNow }
        server.upsert("profiles", listOf(hers(fixture.cases[0].writes[0])), owner)
        assertThrows(FakeSyncServer.Failure.Conflict::class.java) { server.upsert("profiles", listOf(hers(fixture.cases[1].writes[0])), owner) }
    }

    @Test fun aPullIsPagedInServerOrder() {
        val server = FakeSyncServer { serverNow }
        server.maxRows = 2
        val write = hers(fixtures().first { it.table == "check_ins" }.cases[0].writes[0])
        val ids = (0 until 5).map {
            val id = newId()
            server.upsert("check_ins", listOf(write + ("id" to JsonValue.Str(id))), owner)
            id.lowercase()
        }
        var cursor = 0L
        val pulled = mutableListOf<String>()
        while (true) {
            val page = server.rows("check_ins", cursor, owner)
            assertTrue(page.size <= 2)
            val seq = (page.lastOrNull()?.get("server_seq") as? JsonValue.IntV)?.value ?: break
            pulled += page.mapNotNull { it["id"]?.string }
            cursor = seq
        }
        assertEquals(ids, pulled)
    }

    // MARK: Modes, cursors and the queue (the engine's own rules)

    /** Port of SyncScenarioTests.testTheModeMovesOnlyAlongItsPaths. */
    @Test fun theModeMovesOnlyAlongItsPaths() {
        assertEquals(SyncMode.CONNECTING, SyncMode.LOCAL_ONLY.after(SyncMode.Event.CHOOSE_TO_SYNC))
        assertEquals(SyncMode.UPLOADING, SyncMode.CONNECTING.after(SyncMode.Event.SIGNED_IN))
        assertEquals(SyncMode.LOCAL_ONLY, SyncMode.CONNECTING.after(SyncMode.Event.CANCEL))
        assertEquals(SyncMode.SYNCING, SyncMode.UPLOADING.after(SyncMode.Event.COUNTS_MATCHED))
        assertEquals(SyncMode.PAUSED, SyncMode.SYNCING.after(SyncMode.Event.KILL_SWITCH_ON))
        assertEquals(SyncMode.UPLOADING, SyncMode.PAUSED.after(SyncMode.Event.KILL_SWITCH_OFF))
        for (mode in listOf(SyncMode.CONNECTING, SyncMode.UPLOADING, SyncMode.SYNCING, SyncMode.PAUSED)) {
            assertEquals(SyncMode.LOCAL_ONLY, mode.after(SyncMode.Event.LEAVE))
        }
        assertNull(SyncMode.LOCAL_ONLY.after(SyncMode.Event.SIGNED_IN))
        assertNull(SyncMode.LOCAL_ONLY.after(SyncMode.Event.COUNTS_MATCHED))
        assertNull(SyncMode.SYNCING.after(SyncMode.Event.COUNTS_MATCHED))
        assertNull(SyncMode.LOCAL_ONLY.after(SyncMode.Event.LEAVE))
        // The raw values are iOS's, so a restored phone reads the same mode.
        assertEquals(listOf("localOnly", "connecting", "uploading", "syncing", "paused"), SyncMode.entries.map { it.raw })
        assertEquals(SyncMode.LOCAL_ONLY, SyncMode.fromRaw("something newer"))
    }

    /** Port of SyncScenarioTests.testS21_SettingsOffersTheRightDataOptionsInEachMode (D12). */
    @Test fun s21_SettingsOffersTheRightDataOptionsInEachMode() {
        assertEquals(setOf(SyncMode.DataOption.DELETE_ALL_MY_DATA), SyncMode.LOCAL_ONLY.dataOptions)
        assertEquals(setOf(SyncMode.DataOption.DELETE_ALL_MY_DATA), SyncMode.CONNECTING.dataOptions)
        for (mode in listOf(SyncMode.UPLOADING, SyncMode.SYNCING, SyncMode.PAUSED)) {
            assertEquals(
                mode.name,
                setOf(SyncMode.DataOption.DELETE_ACCOUNT, SyncMode.DataOption.STOP_SYNCING, SyncMode.DataOption.SIGN_OUT),
                mode.dataOptions,
            )
        }
    }

    @Test fun cursorsAndTheHealthQueueReadWhatIOSWrites() {
        val cursors = SyncCursors().with("medications", 12).with("check_ins", 40)
        assertEquals("""{"check_ins":40,"medications":12}""", cursors.json)
        assertEquals(cursors, SyncCursors.of(cursors.json))
        assertEquals(SyncCursors(), SyncCursors.of("not json"))
        assertEquals(0L, SyncCursors()["profiles"])

        val queue = HealthUploadQueue(deleteAll = true, ids = mapOf("health_samples" to listOf("C0FFEE00-0000-4000-8000-000000000001")))
        assertEquals("""{"deleteAll":true,"ids":{"health_samples":["C0FFEE00-0000-4000-8000-000000000001"]}}""", queue.json)
        assertEquals(queue, HealthUploadQueue.of(queue.json))
        assertNull(HealthUploadQueue().json)
        assertEquals(HealthUploadQueue(), HealthUploadQueue.of("not json"))
    }

    @Test fun theMinimumVersionComparesNumerically() {
        assertTrue(SyncConfig(true, "1.1.0").allows("1.1.0"))
        assertTrue(SyncConfig(true, "1.9.0").allows("1.10.0"))
        assertTrue(!SyncConfig(true, "1.2.0").allows("1.1.9"))
        assertTrue(!SyncConfig(false, "1.0.0").allows("2.0.0"))
        assertTrue(SyncConfig(true, "1.1").allows("1.1.0"))
    }

    private fun newId() = UUID.randomUUID().toString().uppercase()
}

/** The shared contract fixtures, read as the tests in core/data read them too. */
object SyncFixtures {
    const val OWNER = "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00"

    private val root: File = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures/sync/contract").isDirectory }

    fun load(): List<SyncContractTests.Fixture> =
        File(root, "fixtures/sync/contract").listFiles { f -> f.extension == "json" }!!.sortedBy { it.path }.map { file ->
            val obj = Json.parseToJsonElement(file.readText()).jsonObject
            SyncContractTests.Fixture(
                table = obj["table"]!!.jsonPrimitive.content,
                kind = obj["kind"]!!.jsonPrimitive.content,
                cases = obj["cases"]!!.jsonArray.map { case ->
                    val c = case.jsonObject
                    SyncContractTests.Case(
                        name = c["name"]!!.jsonPrimitive.content,
                        writes = c["writes"]!!.jsonArray.map { JsonValue.row(it as JsonObject) },
                        stored = JsonValue.row(c["stored"] as JsonObject),
                    )
                },
            )
        }

    /** "{owner}" is her account id. */
    fun hers(row: SyncRow): SyncRow = row.mapValues { if (it.value == JsonValue.Str("{owner}")) JsonValue.Str(OWNER) else it.value }
}
