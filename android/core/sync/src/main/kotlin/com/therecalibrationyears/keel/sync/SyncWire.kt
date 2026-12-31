package com.therecalibrationyears.keel.sync

import java.time.DateTimeException
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneOffset
import java.util.Locale
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull

/** One JSON value in a row on the wire (iOS `JSONValue`). Numbers compare by value. */
sealed class JsonValue {
    object Null : JsonValue() {
        override fun toString() = "null"
    }

    class Bool(val value: Boolean) : JsonValue() {
        override fun toString() = value.toString()
    }

    class IntV(val value: Long) : JsonValue() {
        override fun toString() = value.toString()
    }

    class Dbl(val value: Double) : JsonValue() {
        override fun toString() = value.toString()
    }

    class Str(val value: String) : JsonValue() {
        override fun toString() = "\"$value\""
    }

    val number: Double?
        get() = when (this) {
            is IntV -> value.toDouble()
            is Dbl -> value
            else -> null
        }

    val string: String? get() = (this as? Str)?.value

    /** Numbers compare by value: the server may print 2 where the phone sent 2.0. */
    override fun equals(other: Any?): Boolean {
        if (other !is JsonValue) return false
        return when {
            this is Null && other is Null -> true
            this is Bool && other is Bool -> value == other.value
            this is Str && other is Str -> value == other.value
            else -> number != null && number == other.number
        }
    }

    override fun hashCode(): Int = when (this) {
        is Null -> 0
        is Bool -> value.hashCode()
        is Str -> value.hashCode()
        else -> number.hashCode()
    }

    /** As kotlinx.serialization writes it, for a request body. */
    fun toElement(): JsonElement = when (this) {
        is Null -> JsonNull
        is Bool -> JsonPrimitive(value)
        is IntV -> JsonPrimitive(value)
        is Dbl -> JsonPrimitive(value)
        is Str -> JsonPrimitive(value)
    }

    companion object {
        /** A JSON value read by kotlinx.serialization: a number without a fraction or exponent is a whole number. */
        fun of(element: JsonElement): JsonValue = when (element) {
            is JsonNull -> Null
            is JsonPrimitive -> when {
                element.isString -> Str(element.content)
                element.booleanOrNull != null -> Bool(element.booleanOrNull!!)
                element.content.any { it == '.' || it == 'e' || it == 'E' } -> Dbl(element.content.toDouble())
                else -> element.content.toLongOrNull()?.let(::IntV) ?: Dbl(element.content.toDouble())
            }
            is JsonObject, is JsonArray -> throw IllegalArgumentException("a row's value is never an object or a list") // not-copy: error
        }

        /** A row read by kotlinx.serialization. */
        fun row(element: JsonObject): SyncRow = element.mapValues { of(it.value) }
    }
}

/** A row as the Data API sends and receives it: column name to value. */
typealias SyncRow = Map<String, JsonValue>

/**
 * Timestamps on the wire (plan §10; port of iOS `SyncTime`): UTC to the millisecond. Postgres
 * keeps three decimals, so the phone rounds to the millisecond before it sends or compares, and a
 * value that comes back from the server is the one it sent.
 */
object SyncTime {
    /** Milliseconds since 1970, rounded. */
    fun milliseconds(instant: Instant): Long = instant.epochSecond * 1000 + (instant.nano + 500_000) / 1_000_000

    fun instant(milliseconds: Long): Instant = Instant.ofEpochMilli(milliseconds)

    /** The instant rounded to the millisecond. */
    fun rounded(instant: Instant): Instant = instant(milliseconds(instant))

    /** As the phone sends it: "2026-03-04T05:06:07.891Z", always three decimals. */
    fun phoneText(milliseconds: Long): String {
        val (seconds, fraction) = split(milliseconds)
        return seconds + "." + fraction.toString().padStart(3, '0') + "Z"
    }

    /**
     * As Postgres prints a `timestamptz(3)` in UTC: "+00:00", and no trailing zeros in the fraction
     * ("2026-03-05T09:00:00.12+00:00", "2026-03-01T00:00:00+00:00").
     */
    fun serverText(milliseconds: Long): String {
        val (seconds, fraction) = split(milliseconds)
        val digits = fraction.toString().padStart(3, '0').trimEnd('0')
        return seconds + (if (digits.isEmpty()) "" else ".$digits") + "+00:00"
    }

    private val moment = Regex("""^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?(Z|[+-]\d{2}:\d{2})$""")

    /**
     * Reads either form, or any ISO 8601 moment with an offset and up to six decimals, exactly.
     * Null if it isn't one.
     */
    fun parse(text: String): Long? {
        val m = moment.matchEntire(text) ?: return null
        val g = m.groupValues
        val whole = try {
            LocalDateTime.of(g[1].toInt(), g[2].toInt(), g[3].toInt(), g[4].toInt(), g[5].toInt(), g[6].toInt())
                .toEpochSecond(ZoneOffset.UTC)
        } catch (e: DateTimeException) {
            return null
        }
        val zone = g[8]
        var offsetSeconds = 0L
        if (zone != "Z") {
            val sign = if (zone.startsWith("-")) -1 else 1
            val parts = zone.drop(1).split(":").map { it.toLong() }
            offsetSeconds = sign * (parts[0] * 3600 + parts[1] * 60)
        }
        // Microseconds as written, then rounded to the millisecond as Postgres stores them.
        val micro = g[7].padEnd(6, '0').toLong()
        return (whole - offsetSeconds) * 1000 + (micro + 500) / 1000
    }

    private fun split(milliseconds: Long): Pair<String, Int> {
        val seconds = Math.floorDiv(milliseconds, 1000L)
        val fraction = (milliseconds - seconds * 1000).toInt()
        val t = LocalDateTime.ofEpochSecond(seconds, 0, ZoneOffset.UTC)
        val text = String.format(Locale.ROOT, "%04d-%02d-%02dT%02d:%02d:%02d", t.year, t.monthValue, t.dayOfMonth, t.hour, t.minute, t.second)
        return text to fraction
    }
}

/**
 * Rows on the wire, both ways (plan §10, `fixtures/sync/contract/`; port of iOS `SyncWire`). The
 * phone sends whole rows: every column it knows, null where it has nothing, ids as it holds them
 * (upper case) and timestamps as [SyncTime.phoneText]. It reads what the server returns:
 * lower-case uuids, Postgres's timestamps, `server_seq`, and columns a newer app added (ignored).
 */
object SyncWire {
    class DecodeError(message: String) : Exception(message)

    /** The row the phone sends for this record. */
    fun row(record: RemoteRecord): SyncRow {
        val table = SyncTables.named(record.recordType) ?: throw DecodeError("unknown table ${record.recordType}") // not-copy: error
        val row = linkedMapOf<String, JsonValue>(
            "id" to JsonValue.Str(record.id),
            "owner_id" to JsonValue.Str(record.ownerID),
            "created_at" to JsonValue.Str(SyncTime.phoneText(SyncTime.milliseconds(record.createdAt))),
            "updated_at" to JsonValue.Str(SyncTime.phoneText(SyncTime.milliseconds(record.updatedAt))),
        )
        if (table.kind == SyncTable.Kind.ENTRIES) {
            row["deleted_at"] = record.deletedAt?.let { JsonValue.Str(SyncTime.phoneText(SyncTime.milliseconds(it))) } ?: JsonValue.Null
        }
        for (column in table.columns) {
            row[column.name] = record.fields[column.name]?.let { value(it, column.type) } ?: JsonValue.Null
        }
        return row
    }

    private fun value(value: RemoteValue, type: SyncColumnType): JsonValue = when {
        type == SyncColumnType.TIMESTAMP && value is RemoteValue.Date -> JsonValue.Str(SyncTime.phoneText(SyncTime.milliseconds(value.value)))
        type == SyncColumnType.UUID && value is RemoteValue.Uuid -> JsonValue.Str(value.value)
        type == SyncColumnType.INT -> value.asLong?.let { JsonValue.IntV(it) } ?: JsonValue.Null
        type == SyncColumnType.DOUBLE -> value.asDouble?.let { JsonValue.Dbl(it) } ?: JsonValue.Null
        type == SyncColumnType.BOOL -> value.asBool?.let { JsonValue.Bool(it) } ?: JsonValue.Null
        else -> when (value) {
            is RemoteValue.Str -> JsonValue.Str(value.value)
            is RemoteValue.Uuid -> JsonValue.Str(value.value)
            is RemoteValue.Date -> JsonValue.Str(SyncTime.phoneText(SyncTime.milliseconds(value.value)))
            is RemoteValue.IntV -> JsonValue.IntV(value.value)
            is RemoteValue.Dbl -> JsonValue.Dbl(value.value)
            is RemoteValue.Bool -> JsonValue.Bool(value.value)
        }
    }

    /**
     * The record a row from the server (or another phone's row) describes. Null columns are left
     * out of `fields`, as are columns this app doesn't know. Ids come back upper case.
     */
    fun record(row: SyncRow, table: String): RemoteRecord {
        val spec = SyncTables.named(table) ?: throw DecodeError("unknown table $table") // not-copy: error
        val id = row["id"]?.string?.let(Uuids::canonical) ?: throw DecodeError("missing id") // not-copy: error
        val owner = row["owner_id"]?.string ?: throw DecodeError("missing owner_id") // not-copy: error
        fun time(column: String): Instant? = when (val v = row[column]) {
            null, JsonValue.Null -> null
            is JsonValue.Str -> SyncTime.parse(v.value)?.let(SyncTime::instant) ?: throw DecodeError("bad value in $column") // not-copy: error
            else -> throw DecodeError("bad value in $column") // not-copy: error
        }
        val created = time("created_at") ?: throw DecodeError("missing created_at") // not-copy: error
        val updated = time("updated_at") ?: throw DecodeError("missing updated_at") // not-copy: error
        val fields = linkedMapOf<String, RemoteValue>()
        for (column in spec.columns) {
            val json = row[column.name] ?: continue
            if (json == JsonValue.Null) continue
            fields[column.name] = remoteValue(json, column.type) ?: throw DecodeError("bad value in ${column.name}") // not-copy: error
        }
        val serverSeq = (row["server_seq"] as? JsonValue.IntV)?.value
        return RemoteRecord(table, id, owner, created, updated, time("deleted_at"), fields, serverSeq)
    }

    private fun remoteValue(json: JsonValue, type: SyncColumnType): RemoteValue? = when (type) {
        SyncColumnType.TEXT, SyncColumnType.DAY -> json.string?.let(RemoteValue::Str)
        SyncColumnType.INT -> json.number?.let { RemoteValue.IntV(it.toLong()) }
        SyncColumnType.DOUBLE -> json.number?.let(RemoteValue::Dbl)
        SyncColumnType.BOOL -> (json as? JsonValue.Bool)?.let { RemoteValue.Bool(it.value) }
        SyncColumnType.TIMESTAMP -> json.string?.let(SyncTime::parse)?.let { RemoteValue.Date(SyncTime.instant(it)) }
        SyncColumnType.UUID -> json.string?.let(Uuids::canonical)?.let(RemoteValue::Uuid)
    }

    /**
     * A value as the server returns it (what `make_contract.py`'s `stored_value` writes): uuid
     * columns in lower case, timestamps as Postgres prints them, everything else as sent.
     */
    fun serverValue(value: JsonValue, type: SyncColumnType?): JsonValue = when {
        type == SyncColumnType.TIMESTAMP && value is JsonValue.Str ->
            SyncTime.parse(value.value)?.let { JsonValue.Str(SyncTime.serverText(it)) } ?: value
        type == SyncColumnType.UUID && value is JsonValue.Str -> JsonValue.Str(value.value.lowercase())
        else -> value
    }
}
