package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.domain.SymptomCatalog

/**
 * Gives every built-in the id its name has on every phone ([SymptomCatalog.builtInId]; iOS
 * `SymptomRepository.giveBuiltInsTheirIDs`). Builds up to versionCode 6 gave each one a random id
 * per phone, so a database or backup from them holds ids no other phone has (plan P1b, R2).
 *
 * Two rows for one built-in become one: her check-ins' links move to the row changed last, and the
 * other row goes (built-ins are reference data, never uploaded). Neither `updatedAt` nor the sync
 * status changes, on the built-in or on a link that moves: this isn't her edit, and the first sync
 * uploads every row anyway (R14).
 */
object BuiltInSymptomIds {
    /** [symptoms] with every built-in on its id, and where each old id went (only ids that change). */
    data class Plan(val symptoms: List<SymptomEntity>, val moved: Map<String, String>) {
        /** The rows that have a new id: the ones to write before the links move. */
        val renumbered: List<SymptomEntity> get() = symptoms.filter { it.id in moved.values }

        val changesAnything: Boolean get() = moved.isNotEmpty()
    }

    /** Keeps [symptoms]' order, so a restored backup exports in the order it came in. */
    fun plan(symptoms: List<SymptomEntity>): Plan {
        val moved = linkedMapOf<String, String>()
        val keepers = symptoms.filter { !it.isCustom }.groupBy { SymptomCatalog.builtInId(it.name) }.map { (id, rows) ->
            rows.filter { it.id != id }.forEach { moved[it.id] = id }
            // Changed last wins; then the one that already has the id; then a fixed order.
            rows.sortedWith(compareByDescending<SymptomEntity> { it.updatedAt }.thenBy { it.id != id }.thenBy { it.id }).first()
        }.toSet()
        val result = symptoms.mapNotNull { s ->
            when {
                s.isCustom -> s
                s in keepers -> s.copy(id = SymptomCatalog.builtInId(s.name))
                else -> null
            }
        }
        return Plan(result, moved)
    }
}
