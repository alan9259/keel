package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.SymptomChoiceEntity
import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.domain.SymptomCatalog
import com.therecalibrationyears.keel.domain.SyncStatus

/** Her choices for built-in symptoms ([SymptomChoiceEntity], plan P1b, D6). */
object SymptomChoices {
    /**
     * A choice for each built-in she has changed that has none yet (iOS
     * `SymptomRepository.recordChoices`), read from its row: the group it's in, if that isn't the
     * catalog's, and whether she removed it. Databases and backups from builds up to versionCode 6
     * kept her choices only on the rows. Built-ins the catalog dropped are left as they are. The
     * rows must already have their ids ([BuiltInSymptomIds]).
     */
    fun recorded(symptoms: List<SymptomEntity>, chosen: Set<String>, ownerId: String): List<SymptomChoiceEntity> {
        val rows = symptoms.filter { !it.isCustom && it.deletedAt == null }
        val names = rows.map { it.name.lowercase() }.toSet()
        val made = linkedMapOf<String, SymptomChoiceEntity>()
        for (row in rows) {
            // Under an earlier name, unless the current one has its own row.
            val entry = SymptomCatalog.entry(row.name) ?: continue
            if (entry.name.lowercase() != row.name.lowercase() && entry.name.lowercase() in names) continue
            val id = SymptomCatalog.builtInId(entry.name)
            val moved = row.categoryRaw != entry.category.raw
            if (id in chosen || id in made || !(moved || row.isArchived)) continue
            made[id] = SymptomChoiceEntity(
                id = id, categoryRaw = row.categoryRaw.takeIf { moved }, isHidden = row.isArchived, ownerID = ownerId,
                createdAt = row.updatedAt, updatedAt = row.updatedAt, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw,
            )
        }
        return made.values.toList()
    }
}
