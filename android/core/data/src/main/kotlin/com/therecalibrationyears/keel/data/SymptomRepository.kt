package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.CheckInDao
import com.therecalibrationyears.keel.data.db.SymptomChoiceEntity
import com.therecalibrationyears.keel.data.db.SymptomDao
import com.therecalibrationyears.keel.data.db.SymptomEntity
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.QuickChipCandidate
import com.therecalibrationyears.keel.domain.QuickChipRanking
import com.therecalibrationyears.keel.domain.SymptomCatalog
import com.therecalibrationyears.keel.domain.SymptomCategory
import com.therecalibrationyears.keel.domain.SyncStatus
import java.text.Collator
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * The symptom catalog (port of iOS `SymptomRepository`). Built-ins are global reference
 * data (empty owner, never uploaded); her own symptoms are custom and hers.
 */
class SymptomRepository(
    private val dao: SymptomDao,
    private val checkIns: CheckInDao,
    private val settings: SettingsStore,
    private val ownerId: suspend () -> String,
    private val clock: KeelClock,
) {
    private val writes = Mutex()

    /** iOS `localizedCaseInsensitiveCompare`: ignores case, not accents. */
    private val sameName = Collator.getInstance(Locale.getDefault()).apply { strength = Collator.SECONDARY }
    private val byName = Collator.getInstance(Locale.getDefault())

    /**
     * Bring the built-ins in line with [SymptomCatalog], once per catalog version (and again
     * if the store is empty, e.g. after a restore). Version-gated rather than every launch:
     * once she has moved or removed a chip herself, that stays her call. Giving built-ins their
     * ids ([BuiltInSymptomIds]) runs every launch: it changes nothing once they have them.
     *
     * Before any of that, a database from builds up to versionCode 6 gets its built-ins' ids and
     * a choice for each chip she changed ([SymptomChoices], plan P1b), so the catalog step keeps them.
     */
    suspend fun syncBuiltIns() = writes.withLock {
        val stored = settings.symptomCatalogVersion.first()
        val reconcile = stored < SymptomCatalog.VERSION || dao.count() == 0
        giveBuiltInsTheirIds()
        val recorded = SymptomChoices.recorded(dao.all(), dao.choices().map { it.id }.toSet(), ownerId())
        if (recorded.isNotEmpty()) dao.upsertChoices(recorded)
        if (!reconcile) return@withLock
        reconcileBuiltIns()
        settings.setSymptomCatalogVersion(SymptomCatalog.VERSION)
        giveBuiltInsTheirIds() // a built-in renamed by the catalog takes its new name's id
    }

    private suspend fun giveBuiltInsTheirIds() {
        val ids = BuiltInSymptomIds.plan(dao.all())
        if (ids.changesAnything) dao.renumber(ids.renumbered, ids.moved)
    }

    private suspend fun reconcileBuiltIns() {
        val now = clock.now()
        // Written in one transaction at the end (iOS saves the context once), so nothing
        // ever reads a half-seeded catalog. Keyed by id: a later change to a row wins.
        val writes = linkedMapOf<String, SymptomEntity>()
        fun write(s: SymptomEntity) { writes[s.id] = s }
        val all = dao.all()
        val choices = dao.choices().filter { it.deletedAt == null }.associateBy { it.id }
        val builtIns = all.filter { !it.isCustom }.associateBy { it.name.lowercase() }.toMutableMap()
        fun reference(s: SymptomEntity) = s.copy(updatedAt = now, syncStatusRaw = SyncStatus.SYNCED.raw)

        // Carry history across renamed wording rather than stranding it on a hidden chip.
        SymptomCatalog.renamed.forEach { (old, new) ->
            val s = builtIns[old.lowercase()] ?: return@forEach
            if (builtIns[new.lowercase()] != null) return@forEach
            val renamed = reference(s.copy(name = new))
            write(renamed)
            builtIns.remove(old.lowercase()); builtIns[new.lowercase()] = renamed
        }

        // The catalog's group and default-chip set, with her choices on top.
        val catalogNames = mutableSetOf<String>()
        SymptomCatalog.builtIn.forEach { entry ->
            val key = entry.name.lowercase()
            catalogNames += key
            val choice = choices[SymptomCatalog.builtInId(entry.name)]
            val group = choice?.categoryRaw ?: entry.category.raw
            val existing = builtIns[key]
            if (existing != null) {
                write(
                    reference(
                        existing.copy(categoryRaw = group, isArchived = choice?.isHidden ?: existing.isArchived, isDefaultChip = entry.isDefault),
                    ),
                )
            } else {
                write(
                    SymptomEntity(
                        id = SymptomCatalog.builtInId(entry.name), name = entry.name, categoryRaw = group,
                        isCustom = false, isArchived = choice?.isHidden ?: false, isDefaultChip = entry.isDefault, ownerID = "",
                        createdAt = now, updatedAt = now, syncStatusRaw = SyncStatus.SYNCED.raw,
                    ),
                )
            }
        }

        // Built-ins the catalog dropped: archive, never delete, so past entries keep their labels.
        builtIns.values.filter { !it.isArchived && it.name.lowercase() !in catalogNames }
            .forEach { write(reference(it.copy(isArchived = true))) }
        dao.upsertAll(writes.values.toList())
    }

    /** Active symptoms (not archived), by name in her language's order. */
    fun observeActive(): Flow<List<SymptomEntity>> = dao.observeActive().map { list -> list.sortedWith(compareBy(byName) { it.name }) }

    suspend fun allActive(): List<SymptomEntity> = observeActive().first()

    /**
     * The quick chips shown before "more": her most-logged first, then the default chips,
     * as many as there are default chips.
     */
    suspend fun defaultChips(): List<SymptomEntity> {
        val active = allActive()
        val candidates = active.map { QuickChipCandidate(it.id, it.name, it.isDefaultChip) }
        val limit = maxOf(candidates.count { it.isDefaultChip }, 1)
        val counts = checkIns.usageCounts().associate { it.symptomId to it.uses }
        val byId = active.associateBy { it.id }
        return QuickChipRanking.rankedIds(candidates, counts, limit).mapNotNull(byId::get)
    }

    /** Built-in groups that have symptoms, in display order (iOS `grouped()`). */
    suspend fun grouped(): List<Pair<SymptomCategory, List<SymptomEntity>>> {
        val all = allActive()
        return SymptomCategory.entries.mapNotNull { c ->
            all.filter { it.categoryRaw == c.raw }.takeIf { it.isNotEmpty() }?.let { c to it }
        }
    }

    suspend fun search(query: String): List<SymptomEntity> {
        val q = query.trim()
        return allActive().let { all -> if (q.isEmpty()) all else all.filter { it.name.contains(q, ignoreCase = true) } }
    }

    /**
     * Her own symptom in a group (built-in raw value or a group she made). Reuses a match
     * ignoring case and surrounding spaces, so nothing is duplicated.
     */
    suspend fun findOrCreateCustom(name: String, categoryRaw: String): SymptomEntity = writes.withLock {
        val trimmed = name.trim()
        allActive().firstOrNull { sameName.compare(it.name, trimmed) == 0 }?.let { return@withLock it }
        val now = clock.now()
        SymptomEntity(
            id = UUID.randomUUID().toString().uppercase(), name = trimmed, categoryRaw = categoryRaw,
            isCustom = true, ownerID = ownerId(), createdAt = now, updatedAt = now,
        ).also { dao.upsert(it) }
    }

    /**
     * "Remove from list": archived, so past entries keep it and it can come back. For a built-in
     * that's her choice, kept as its own record (plan P1b, D6); her own symptom's row is hers.
     */
    suspend fun archive(symptom: SymptomEntity) {
        if (symptom.isCustom) touch(symptom.copy(isArchived = true)) else choose(symptom.copy(isArchived = true)) { it.copy(isHidden = true) }
    }

    suspend fun rename(symptom: SymptomEntity, name: String) {
        val trimmed = name.trim()
        // A built-in keeps its name: it's the catalog key its id comes from (plan P1b).
        if (symptom.isCustom && trimmed.isNotEmpty() && trimmed != symptom.name) touch(symptom.copy(name = trimmed))
    }

    /** Move to another group (drag and drop in the picker). For a built-in that's her choice, as with [archive]. */
    suspend fun move(symptom: SymptomEntity, categoryRaw: String) {
        if (symptom.categoryRaw == categoryRaw) return
        if (symptom.isCustom) return touch(symptom.copy(categoryRaw = categoryRaw))
        val catalogGroup = SymptomCatalog.entry(symptom.name)?.category?.raw
        choose(symptom.copy(categoryRaw = categoryRaw)) { it.copy(categoryRaw = categoryRaw.takeIf { raw -> raw != catalogGroup }) }
    }

    /**
     * A built-in's row as [changed] (reference data, never uploaded), and her choice for it, made
     * from how its row looked if she has none yet, then changed and queued to upload.
     */
    private suspend fun choose(changed: SymptomEntity, change: (SymptomChoiceEntity) -> SymptomChoiceEntity) = writes.withLock {
        val now = clock.now()
        val before = dao.all().single { it.id == changed.id }
        val catalogGroup = SymptomCatalog.entry(before.name)?.category?.raw
        val choice = dao.choices().firstOrNull { it.id == before.id } ?: SymptomChoiceEntity(
            id = before.id, categoryRaw = before.categoryRaw.takeIf { it != catalogGroup }, isHidden = before.isArchived,
            ownerID = ownerId(), createdAt = now, updatedAt = now,
        )
        dao.choose(
            changed.copy(updatedAt = now, syncStatusRaw = SyncStatus.SYNCED.raw),
            change(choice).copy(deletedAt = null, updatedAt = now, syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw),
        )
    }

    private suspend fun touch(s: SymptomEntity) = writes.withLock {
        dao.upsert(s.copy(updatedAt = clock.now(), syncStatusRaw = SyncStatus.PENDING_UPLOAD.raw))
    }
}
