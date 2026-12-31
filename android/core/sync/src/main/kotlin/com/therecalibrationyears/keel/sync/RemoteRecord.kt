package com.therecalibrationyears.keel.sync

import java.time.Instant

/** A single value in a synced record (port of iOS `RemoteValue`). */
sealed class RemoteValue {
    data class Str(val value: String) : RemoteValue()
    data class IntV(val value: Long) : RemoteValue()
    data class Dbl(val value: Double) : RemoteValue()
    data class Bool(val value: Boolean) : RemoteValue()
    data class Date(val value: Instant) : RemoteValue()
    /** A uuid, upper case as the phones hold them. */
    data class Uuid(val value: String) : RemoteValue()

    // Tolerant accessors: read through whatever representation came back.
    val asString: String?
        get() = when (this) {
            is Str -> value
            is Uuid -> value
            else -> null
        }

    val asLong: Long?
        get() = when (this) {
            is IntV -> value
            is Dbl -> value.toLong()
            is Bool -> if (value) 1 else 0
            else -> null
        }

    val asInt: Int? get() = asLong?.toInt()

    val asDouble: Double?
        get() = when (this) {
            is Dbl -> value
            is IntV -> value.toDouble()
            else -> null
        }

    val asBool: Boolean?
        get() = when (this) {
            is Bool -> value
            is IntV -> value != 0L
            is Dbl -> value != 0.0
            else -> null
        }

    val asInstant: Instant? get() = (this as? Date)?.value

    val asUuid: String?
        get() = when (this) {
            is Uuid -> value
            is Str -> Uuids.canonical(value)
            else -> null
        }

    companion object {
        fun of(value: String?): RemoteValue? = value?.let(::Str)
        fun of(value: Int?): RemoteValue? = value?.let { IntV(it.toLong()) }
        fun of(value: Double?): RemoteValue? = value?.let(::Dbl)
        fun of(value: Boolean?): RemoteValue? = value?.let(::Bool)
        fun of(value: Instant?): RemoteValue? = value?.let(::Date)
        fun uuid(value: String?): RemoteValue? = value?.let { Uuids.canonical(it) ?: it }?.let(::Uuid)
    }
}

/**
 * One row of a server table, backend-neutral (port of iOS `RemoteRecord`): the envelope, then the
 * table's own columns by their server names ([SyncTables]). [SyncWire] turns it into the JSON the
 * Data API takes and back; nothing above the provider sees a server row.
 */
data class RemoteRecord(
    /** The server table ([SyncTables]). */
    val recordType: String,
    /** Upper case, as the phones hold ids. */
    val id: String,
    val ownerID: String,
    val createdAt: Instant,
    val updatedAt: Instant,
    val deletedAt: Instant? = null,
    /** The table's own columns by server name; a column with no value is left out. */
    val fields: Map<String, RemoteValue> = emptyMap(),
    /** The server's change cursor for this row, on rows it returns (her entries only). */
    val serverSeq: Long? = null,
)

/** Uuids as the phones hold them: upper case (iOS `UUID.uuidString`; Android ids since M0). */
object Uuids {
    private val shape = Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

    /** The id in upper case, or null if it isn't a uuid. */
    fun canonical(text: String): String? = if (shape.matches(text)) text.uppercase() else null
}
