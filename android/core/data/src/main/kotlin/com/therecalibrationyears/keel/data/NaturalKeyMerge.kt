package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.UserProfileEntity
import com.therecalibrationyears.keel.domain.NameBasedUuid
import com.therecalibrationyears.keel.domain.NaturalKeys
import java.time.Instant

/**
 * Gives per-day records their key's id ([NaturalKeys]) and makes the records that share a key one
 * (iOS `NaturalKeys.giveRecordsTheirIDs`; plan P1c, R4). Builds up to versionCode 6 gave each a random
 * id, so a database or backup from them can hold two for one key.
 *
 * A record already on a name-based id keeps it, even when its key would now give another day (she
 * changed time zone): ids never change once made, so this runs at every launch and on restore and
 * changes nothing the second time. A record with no key (a dose whose medicine isn't there) is left
 * as it is. Which record of a key is kept: [NaturalKeys.keptFirst]. The others go (nothing has
 * uploaded them). Neither `updatedAt` nor the sync status changes: the first sync uploads every row
 * anyway (R14).
 */
object NaturalKeyMerge {
    /** [rows] after the merge, in their order; [deleted]: ids that are gone, old ids of renumbered rows included. */
    data class Plan<T>(val rows: List<T>, val deleted: List<String>, val renumbered: List<T>) {
        val changesAnything: Boolean get() = deleted.isNotEmpty()
    }

    fun <T> plan(
        rows: List<T>,
        id: (T) -> String,
        key: (T) -> String?,
        live: (T) -> Boolean,
        updatedAt: (T) -> Instant,
        withId: (T, String) -> T,
    ): Plan<T> {
        val keyOf = rows.associateWith { row -> if (NameBasedUuid.isNameBased(id(row))) id(row) else key(row) }
        val kept = rows.filter { keyOf[it] != null }.groupBy { keyOf.getValue(it)!! }.mapValues { (k, group) ->
            group.minWith { a, b ->
                NaturalKeys.keptFirst.compare(
                    NaturalKeys.Candidate(live(a), updatedAt(a), id(a) == k, id(a)),
                    NaturalKeys.Candidate(live(b), updatedAt(b), id(b) == k, id(b)),
                )
            }
        }
        val deleted = mutableListOf<String>()
        val renumbered = mutableListOf<T>()
        val result = rows.mapNotNull { row ->
            val k = keyOf[row] ?: return@mapNotNull row
            when {
                kept.getValue(k) !== row -> { deleted += id(row); null }
                id(row) != k -> withId(row, k).also { deleted += id(row); renumbered += it }
                else -> row
            }
        }
        return Plan(result, deleted, renumbered)
    }

    /**
     * Her profile goes on [NaturalKeys.PROFILE_ID] (iOS `giveProfileItsID`; plan R12, P1d). Builds up
     * to versionCode 6 gave it a random id, and a backup can hold several. The one kept is the one
     * the app shows (`UserProfileDao.current`): [NaturalKeys.profileKeptFirst]. The others go, with
     * `updatedAt` and the sync status unchanged, as for the records above.
     */
    fun profiles(rows: List<UserProfileEntity>): Plan<UserProfileEntity> {
        val kept = rows.minWithOrNull { a, b ->
            NaturalKeys.profileKeptFirst.compare(candidate(a), candidate(b))
        } ?: return Plan(emptyList(), emptyList(), emptyList())
        val deleted = rows.filter { it !== kept }.map { it.id }.toMutableList()
        val renumbered = if (kept.id == NaturalKeys.PROFILE_ID) emptyList() else listOf(kept.copy(id = NaturalKeys.PROFILE_ID))
        if (renumbered.isNotEmpty()) deleted += kept.id
        return Plan(listOf(renumbered.firstOrNull() ?: kept), deleted, renumbered)
    }

    private fun candidate(p: UserProfileEntity) =
        NaturalKeys.ProfileCandidate(p.deletedAt == null, p.createdAt, p.id == NaturalKeys.PROFILE_ID, p.id)
}
