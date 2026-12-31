package com.therecalibrationyears.keel.sync

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.jsonObject

/**
 * Health rows the server still has after this phone removed them (plan §6, S14; port of iOS
 * `HealthUploadQueue`), kept in `device_state.healthDeletionsJSON` until a sync deletes them there.
 * Only while she backs up her Health Connect imports; turning that off asks the server to delete
 * every one. The JSON is iOS's: `{"deleteAll":true,"ids":{"health_samples":["…"]}}`, keys sorted.
 */
data class HealthUploadQueue(
    /** Delete every health row of hers on the server (she turned health backup off). */
    val deleteAll: Boolean = false,
    /** Ids to delete, by table. */
    val ids: Map<String, List<String>> = emptyMap(),
) {
    val isEmpty: Boolean get() = !deleteAll && ids.values.all { it.isEmpty() }

    val json: String?
        get() {
            if (isEmpty) return null
            val idObject = JsonObject(ids.toSortedMap().mapValues { (_, list) -> JsonArray(list.map(::JsonPrimitive)) })
            return JsonObject(sortedMapOf("deleteAll" to JsonPrimitive(deleteAll), "ids" to idObject)).toString()
        }

    /** With these ids of [table] added. */
    fun noting(table: String, removed: List<String>): HealthUploadQueue =
        if (removed.isEmpty()) this else copy(ids = ids + (table to (ids[table].orEmpty() + removed)))

    companion object {
        fun of(json: String?): HealthUploadQueue = try {
            val obj = Json.parseToJsonElement(json ?: return HealthUploadQueue()).jsonObject
            HealthUploadQueue(
                deleteAll = (obj["deleteAll"] as? JsonPrimitive)?.booleanOrNull ?: false,
                ids = (obj["ids"] as? JsonObject)?.mapValues { (_, v) ->
                    (v as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList()
                } ?: emptyMap(),
            )
        } catch (e: IllegalArgumentException) {
            HealthUploadQueue()
        }
    }
}
