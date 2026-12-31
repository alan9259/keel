package com.therecalibrationyears.keel.sync

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull

/**
 * Where this phone is with sync (plan §10, §11; port of iOS `SyncMode`). Kept in
 * `device_state.syncModeRaw`, with the iOS raw values.
 *
 *     localOnly ─choose─▶ connecting ─signed in─▶ uploading ─counts match─▶ syncing
 *                              │                     ▲   │                    │  ▲
 *                              └──cancel──▶ localOnly │   └──kill switch──▶ paused
 *                                                     └────── kill switch off ─┘
 *
 * Stop syncing, sign out and delete account go back to local-only from any mode.
 */
enum class SyncMode(val raw: String) {
    /** Everything stays on this phone; nothing is built that could reach a server (S17). */
    LOCAL_ONLY("localOnly"),
    /** She chose to back up and sync and is signing in (or confirming her email, D3). */
    CONNECTING("connecting"),
    /** Signed in: her rows are on their way up, and the server's counts haven't matched yet. */
    UPLOADING("uploading"),
    /** Backed up: the counts matched once, and changes go both ways. */
    SYNCING("syncing"),
    /** The kill switch is on, or this version is below the minimum: nothing sent, nothing deleted, the queue kept (S11). */
    PAUSED("paused");

    enum class Event {
        CHOOSE_TO_SYNC,
        CANCEL,
        SIGNED_IN,
        COUNTS_MATCHED,
        KILL_SWITCH_ON,
        KILL_SWITCH_OFF,
        /** Stop syncing, sign out or delete account. */
        LEAVE,
    }

    /** The mode after [event], or null when it doesn't apply in this mode. */
    fun after(event: Event): SyncMode? = when {
        this == LOCAL_ONLY && event == Event.CHOOSE_TO_SYNC -> CONNECTING
        this == CONNECTING && event == Event.CANCEL -> LOCAL_ONLY
        this == CONNECTING && event == Event.SIGNED_IN -> UPLOADING
        this == UPLOADING && event == Event.COUNTS_MATCHED -> SYNCING
        (this == UPLOADING || this == SYNCING) && event == Event.KILL_SWITCH_ON -> PAUSED
        // Back to uploading, which checks the counts again before saying she's backed up.
        this == PAUSED && event == Event.KILL_SWITCH_OFF -> UPLOADING
        this != LOCAL_ONLY && event == Event.LEAVE -> LOCAL_ONLY
        else -> null
    }

    /** Signed in to an account: the engine runs. */
    val isSignedIn: Boolean get() = this == UPLOADING || this == SYNCING || this == PAUSED

    /** What Settings offers for her data in this mode (D10, D12, D14, S21). */
    val dataOptions: Set<DataOption>
        get() = if (isSignedIn) setOf(DataOption.DELETE_ACCOUNT, DataOption.STOP_SYNCING, DataOption.SIGN_OUT) else setOf(DataOption.DELETE_ALL_MY_DATA)

    enum class DataOption {
        /** Local-only: clear this phone (as today). */
        DELETE_ALL_MY_DATA,
        /** Delete the account, the server copy and this phone's data (D14). */
        DELETE_ACCOUNT,
        /** Delete the account and the server copy, keep this phone's data (D10). */
        STOP_SYNCING,
        /** Keep the account, remove her data from this phone (D5). */
        SIGN_OUT,
    }

    companion object {
        fun fromRaw(raw: String?): SyncMode = entries.firstOrNull { it.raw == raw } ?: LOCAL_ONLY
    }
}

/**
 * How far each table's pull got: the last `server_seq` this phone applied, by table (iOS
 * `SyncCursors`). Saved in `device_state.syncCursorsJSON` with the rows they describe.
 */
data class SyncCursors(val byTable: Map<String, Long> = emptyMap()) {
    operator fun get(table: String): Long = byTable[table] ?: 0

    fun with(table: String, cursor: Long) = SyncCursors(byTable + (table to cursor))

    /** Keys sorted, as iOS writes it. */
    val json: String get() = JsonObject(byTable.toSortedMap().mapValues { JsonPrimitive(it.value) }).toString()

    companion object {
        fun of(json: String?): SyncCursors = try {
            val obj = Json.parseToJsonElement(json ?: return SyncCursors()).jsonObject
            SyncCursors(obj.mapNotNull { (k, v) -> (v as? JsonPrimitive)?.longOrNull?.let { k to it } }.toMap())
        } catch (e: IllegalArgumentException) {
            SyncCursors()
        }
    }
}
