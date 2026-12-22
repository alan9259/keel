package com.therecalibrationyears.keel.data

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject

/** Port of `BackupComparison` in KeelTests/SharedFixtureTests.swift: two backups, record by record. */
object BackupComparison {
    /** The profile fields that describe the exporting phone ([com.therecalibrationyears.keel.data.backup.ExportingPhone]). */
    val PHONE_FIELDS = setOf("healthKitAuthorized", "localeID", "timeZoneID", "appVersion", "deviceModel", "osVersion")

    /**
     * One line per difference, empty when both hold the same records: the same top-level fields, and
     * in each table the same records (by id, in any order) with the same fields. The archive's own
     * `exportedAt` and `appVersion` describe the export, not her data, and so do the profile's phone
     * fields ([PHONE_FIELDS]: the exporting phone's Health Connect connection and details, plan R5),
     * which every export writes afresh. Duplicate ids, rows without one and a change in row count are
     * differences too. Numbers compare by value.
     * [allowingNewFields] (the upgrade tests) lets [actual] carry fields [expected] lacks, for
     * fields an older build's format didn't have.
     */
    fun differences(expected: ByteArray, actual: ByteArray, allowingNewFields: Boolean = false): List<String> {
        val want = Archive(expected)
        val got = Archive(actual)
        fun same(a: JsonElement?, b: JsonElement?): Boolean {
            if (a is JsonPrimitive && b is JsonPrimitive && !a.isString && !b.isString) {
                val x = a.doubleOrNull
                val y = b.doubleOrNull
                if (x != null && y != null) return x == y
            }
            return a == b
        }
        val lines = (want.problems.map { "expected $it" } + got.problems.map { "actual $it" }).toMutableList()
        for (key in (want.fields.keys + got.fields.keys).sorted()) {
            if (!same(want.fields[key], got.fields[key])) lines += "$key: ${want.fields[key] ?: "(absent)"} became ${got.fields[key] ?: "(absent)"}"
        }
        for (table in (want.counts.keys + got.counts.keys).sorted()) {
            if (want.counts[table] != got.counts[table]) lines += "$table: ${want.counts[table] ?: 0} rows became ${got.counts[table] ?: 0}"
            val a = want.tables[table].orEmpty()
            val b = got.tables[table].orEmpty()
            (a.keys - b.keys).sorted().forEach { lines += "$table $it: missing" }
            (b.keys - a.keys).sorted().forEach { lines += "$table $it: extra" }
            for (id in (a.keys intersect b.keys).sorted()) {
                val x = a.getValue(id)
                val y = b.getValue(id)
                for (key in (x.keys + y.keys).sorted()) {
                    if (!same(x[key], y[key]) && !(allowingNewFields && x[key] == null)) lines += "$table $id.$key: ${x[key] ?: "(absent)"} became ${y[key] ?: "(absent)"}"
                }
            }
        }
        return lines
    }

    private class Archive(data: ByteArray) {
        val fields = mutableMapOf<String, JsonElement>()
        val tables = mutableMapOf<String, Map<String, JsonObject>>()
        val counts = mutableMapOf<String, Int>()
        val problems = mutableListOf<String>()

        init {
            for ((key, value) in Json.parseToJsonElement(data.decodeToString()).jsonObject) {
                if (value is JsonArray) {
                    counts[key] = value.size
                    val byId = mutableMapOf<String, JsonObject>()
                    for (row in value) {
                        val id = (row.jsonObject["id"] as? JsonPrimitive)?.content
                        if (id == null) { problems += "$key: a row with no id"; continue }
                        if (id in byId) problems += "$key $id: two rows with this id"
                        byId[id] = if (key == "profiles") JsonObject(row.jsonObject - PHONE_FIELDS) else row.jsonObject
                    }
                    tables[key] = byId
                } else if (key != "exportedAt" && key != "appVersion") {
                    fields[key] = value
                }
            }
        }
    }
}
