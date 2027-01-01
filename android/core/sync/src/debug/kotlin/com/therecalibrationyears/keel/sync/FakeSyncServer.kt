package com.therecalibrationyears.keel.sync

import java.time.Instant

/**
 * The dev server's rules, in memory, for the engine's tests and the debug probe (plan P3b, L4;
 * port of iOS `FakeSyncServer`). It keeps rows as the server does, JSON by column, and applies what
 * the migration's write trigger and row-level security do
 * (supabase/migrations/20261230130012_sync_schema.sql):
 *
 * - a row belongs to the account that writes it, and nobody else can read or write it;
 * - last write wins on `updated_at`: an older change is dropped, the same time goes through;
 * - an `updated_at` more than 5 minutes ahead of the server's clock becomes the server's time;
 * - a tombstone keeps its envelope and loses everything else;
 * - every write to her entries gets the next `server_seq`, the change cursor pulls follow;
 * - an upsert sets only the columns it sends, and one request is all or nothing.
 *
 * `SyncContractTests` holds it to `fixtures/sync/contract/`, the cases P2's pgTAP tests hold the real
 * server to, so a scenario that passes here means the same there. Debug builds only.
 */
class FakeSyncServer(var now: () -> Instant = { Instant.now() }) {
    sealed class Failure(message: String) : Exception(message) {
        /** Row-level security: another account's row, or not signed in (HTTP 401/403). */
        class NotAllowed : Failure("not allowed")
        /** The same row twice in one request (Postgres 21000), or a second profile (23505). */
        class Conflict(reason: String) : Failure(reason)
        /** A row without a usable id or time (HTTP 400). */
        class BadRow(reason: String) : Failure(reason)
    }

    /** `app_config`: the kill switch and the lowest app version allowed to sync. */
    @Volatile var syncEnabled = true
    @Volatile var minAppVersion = "1.1.0"
    /** The Data API's max rows: a select returns at most this many. */
    @Volatile var maxRows = 1000

    /** table → owner → id (lower case) → row, as stored. */
    private val tables = mutableMapOf<String, MutableMap<String, MutableMap<String, SyncRow>>>()
    private var lastSeq = 0L

    // MARK: Writes

    /**
     * `POST /rest/v1/<table>?on_conflict=owner_id,id` with merge-duplicates and
     * return=representation: the rows the server stored. A dropped row (older than the stored one)
     * isn't returned.
     */
    @Synchronized
    fun upsert(table: String, rows: List<SyncRow>, owner: String): List<SyncRow> {
        val spec = SyncTables.named(table) ?: throw Failure.BadRow("no table $table")
        val me = owner.lowercase()
        // Work on copies: one request is all or nothing.
        val working = tables[table].orEmpty().mapValues { it.value.toMutableMap() }.toMutableMap()
        var seq = lastSeq
        val seen = mutableSetOf<String>()
        val stored = mutableListOf<SyncRow>()
        for (sent in rows) {
            // The policy's check: her own rows only. A row without an owner takes hers.
            val given = sent["owner_id"]
            if (given != null && given != JsonValue.Null && given.string?.lowercase() != me) throw Failure.NotAllowed()
            val id = sent["id"]?.string?.let(Uuids::canonical)?.lowercase() ?: throw Failure.BadRow("id")
            if (!seen.add(id)) throw Failure.Conflict("the same row twice in one request")
            val old = working[me]?.get(id)
            val row = (old ?: blankRow(spec, me)).toMutableMap()
            for ((column, value) in sent) {
                if (column == "server_seq") continue
                val type = spec.type(column) ?: continue
                if (column == "deleted_at" && spec.kind != SyncTable.Kind.ENTRIES) continue
                row[column] = SyncWire.serverValue(value, type)
            }
            row["id"] = JsonValue.Str(id)
            row["owner_id"] = JsonValue.Str(me)
            if (old == null) {
                val stamp = JsonValue.Str(SyncTime.serverText(SyncTime.milliseconds(now())))
                if (row["created_at"] == JsonValue.Null) row["created_at"] = stamp
                if (row["updated_at"] == JsonValue.Null) row["updated_at"] = stamp
            }
            var updated = row["updated_at"]?.string?.let(SyncTime::parse) ?: throw Failure.BadRow("updated_at")
            // The trigger: a clock far ahead becomes the server's (truncated to the millisecond).
            val serverNow = now()
            if (updated > SyncTime.milliseconds(serverNow.plusSeconds(5 * 60))) {
                updated = serverNow.toEpochMilli()
                row["updated_at"] = JsonValue.Str(SyncTime.serverText(updated))
            }
            val before = old?.get("updated_at")?.string?.let(SyncTime::parse)
            if (before != null && updated < before) continue   // last write wins: the server keeps its newer row
            if (spec.kind == SyncTable.Kind.ENTRIES) {
                val deleted = row["deleted_at"]
                if (deleted != null && deleted != JsonValue.Null) spec.columns.forEach { row[it.name] = JsonValue.Null }
                seq += 1
                row["server_seq"] = JsonValue.IntV(seq)
            }
            if (table == RecordType.PROFILE && working[me].orEmpty().values.any { it["id"] != JsonValue.Str(id) }) {
                throw Failure.Conflict("one profile per account")
            }
            working.getOrPut(me) { mutableMapOf() }[id] = row
            stored += row
        }
        tables[table] = working
        lastSeq = seq
        return stored
    }

    /** `DELETE /rest/v1/<table>?id=in.(…)`: her health rows only (she can't delete her entries). */
    @Synchronized
    fun delete(table: String, ids: List<String>, owner: String) {
        if (SyncTables.named(table)?.kind != SyncTable.Kind.HEALTH) throw Failure.NotAllowed()
        ids.forEach { tables[table]?.get(owner.lowercase())?.remove(it.lowercase()) }
    }

    /** Every health row of hers in the table (her consent turned off, plan §6, S14). */
    @Synchronized
    fun deleteAll(table: String, owner: String) {
        if (SyncTables.named(table)?.kind != SyncTable.Kind.HEALTH) throw Failure.NotAllowed()
        tables[table]?.remove(owner.lowercase())
    }

    /**
     * The `delete-account` function: her account and, through it, every row. The ticket is recorded
     * first, as the real function records its hash.
     */
    @Synchronized
    fun deleteAccount(owner: String, ticket: String? = null) {
        if (ticket != null) tickets.putIfAbsent(ticket, owner.lowercase())
        tables.values.forEach { it.remove(owner.lowercase()) }
        deleted += owner.lowercase()
    }

    /** The `deletion-status` function. */
    @Synchronized
    fun deletionStatus(ticket: String): DeletionStatus {
        val owner = tickets[ticket] ?: return DeletionStatus.UNKNOWN
        return if (owner in deleted) DeletionStatus.DELETED else DeletionStatus.NOT_DELETED
    }

    /** Records a ticket without deleting (the server failed after recording it). */
    @Synchronized
    fun recordTicketOnly(ticket: String, owner: String) { tickets[ticket] = owner.lowercase() }

    /** Deletion tickets: the account each was sent for. */
    private val tickets = mutableMapOf<String, String>()
    /** Accounts deleted. */
    private val deleted = mutableSetOf<String>()

    // MARK: Reads

    /** A pull page: her rows after the cursor, in `server_seq` order, at most `maxRows`. */
    @Synchronized
    fun rows(table: String, after: Long, owner: String, limit: Int? = null): List<SyncRow> =
        tables[table]?.get(owner.lowercase()).orEmpty().values
            .filter { seq(it) > after }.sortedBy(::seq).take(minOf(limit ?: maxRows, maxRows))

    /** Her rows with these ids, as stored. */
    @Synchronized
    fun rows(table: String, ids: List<String>, owner: String): List<SyncRow> {
        val mine = tables[table]?.get(owner.lowercase()).orEmpty()
        return ids.mapNotNull { mine[it.lowercase()] }
    }

    /** The row as stored, whoever's it is (for tests). */
    @Synchronized
    fun stored(table: String, owner: String, id: String): SyncRow? = tables[table]?.get(owner.lowercase())?.get(id.lowercase())

    data class TableCount(val table: String, val live: Int, val tombstones: Int)

    /** `sync_counts()`: her live rows and tombstones in every table, in the server's order. */
    @Synchronized
    fun counts(owner: String): List<TableCount> = SyncTables.all.map { spec ->
        val mine = tables[spec.name]?.get(owner.lowercase()).orEmpty().values
        val tombstones = mine.count { (it["deleted_at"] ?: JsonValue.Null) != JsonValue.Null }
        TableCount(spec.name, mine.size - tombstones, tombstones)
    }

    private fun blankRow(spec: SyncTable, owner: String): SyncRow {
        val row = linkedMapOf<String, JsonValue>(
            "id" to JsonValue.Null, "owner_id" to JsonValue.Str(owner), "created_at" to JsonValue.Null, "updated_at" to JsonValue.Null,
        )
        if (spec.kind == SyncTable.Kind.ENTRIES) row["deleted_at"] = JsonValue.Null
        spec.columns.forEach { row[it.name] = JsonValue.Null }
        return row
    }

    private fun seq(row: SyncRow): Long = (row["server_seq"] as? JsonValue.IntV)?.value ?: 0
}
