package com.therecalibrationyears.keel.data.db

import androidx.room.Entity
import androidx.room.PrimaryKey
import com.therecalibrationyears.keel.domain.SyncStatus
import java.time.Instant

/**
 * Port of iOS `SymptomChoice` (plan P1b, D6): her choice for a built-in symptom, the group she
 * moved it to or that she removed it from her list. Built-ins are reference data, the same on every
 * phone; this is the part that's hers, kept apart so a catalog update never undoes it and so it can
 * sync as her own small record. One per built-in she has changed; the built-in's row shows its
 * effect (`SymptomRepository`). Her own symptoms need none: their rows are hers.
 */
@Entity(tableName = "symptom_choice")
data class SymptomChoiceEntity(
    /** The built-in's id (`SymptomCatalog.builtInId`), so there's one choice per built-in. */
    @PrimaryKey val id: String,
    /** The group she moved it to (a built-in group's raw value or one she made); null keeps the catalog's group. */
    val categoryRaw: String? = null,
    /** She removed it from her list ("Remove from list" in the picker). */
    val isHidden: Boolean = false,
    val ownerID: String,
    val createdAt: Instant,
    val updatedAt: Instant,
    val deletedAt: Instant? = null,
    val syncStatusRaw: String = SyncStatus.PENDING_UPLOAD.raw,
)
