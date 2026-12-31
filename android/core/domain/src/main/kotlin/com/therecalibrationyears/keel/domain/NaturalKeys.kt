package com.therecalibrationyears.keel.domain

import java.nio.ByteBuffer
import java.security.MessageDigest
import java.time.Instant
import java.time.LocalDate
import java.util.UUID

/**
 * A name-based UUID (version 5, RFC 4122; iOS `NameBasedUUID`): SHA-1 of a namespace and a name,
 * UTF-8. The same name gives the same id on every phone, Android or iOS, which is what makes built-in
 * symptoms (P1b) and per-day records (P1c) one record across phones.
 */
object NameBasedUuid {
    /** Upper case, as iOS writes a UUID. */
    fun make(namespace: UUID, name: String): String {
        val space = ByteBuffer.allocate(16).putLong(namespace.mostSignificantBits).putLong(namespace.leastSignificantBits).array()
        val bytes = MessageDigest.getInstance("SHA-1").run { update(space); digest(name.toByteArray(Charsets.UTF_8)) }
        bytes[6] = (bytes[6].toInt() and 0x0F or 0x50).toByte() // version 5
        bytes[8] = (bytes[8].toInt() and 0x3F or 0x80).toByte() // RFC 4122 variant
        val buffer = ByteBuffer.wrap(bytes, 0, 16)
        return UUID(buffer.long, buffer.long).toString().uppercase()
    }

    /** True for a name-based id. Every other id Keel has written is random (version 4). */
    fun isNameBased(id: String): Boolean = id.length == 36 && id[14] == '5'
}

/**
 * Ids for per-day records (iOS `NaturalKeys`; plan P1c, finding R4): a dose, an activity and a period
 * day each have one record per day, so their id comes from that key. Two phones logging the same
 * dose give it the same id, and sync makes it one record instead of two.
 * `fixtures/sync/natural-keys.json` lists sample keys and ids; both suites check them. Her profile
 * gets a fixed id the same way ([PROFILE_ID], P1d, R12), so she has one per account.
 *
 * Her account isn't in the key, so signing in never changes an id (the server keys rows by owner and
 * id). The day is the calendar date as the phone reads it when the record is written.
 */
object NaturalKeys {
    val NAMESPACE: UUID = UUID.fromString("D61EF20F-ABEB-4418-B95E-5ED08F056462")

    /** A dose: the medicine, the day, and the dose slot (null for a whole-day tick). */
    fun medicationLogId(medicationId: String, day: LocalDate, slot: String?): String =
        NameBasedUuid.make(NAMESPACE, "medication-log|${medicationId.uppercase()}|$day|${slot.orEmpty()}")

    fun activityLogId(activityId: String, day: LocalDate): String = NameBasedUuid.make(NAMESPACE, "activity-log|$activityId|$day")

    fun cycleEntryId(typeRaw: String, day: LocalDate): String = NameBasedUuid.make(NAMESPACE, "cycle-entry|$typeRaw|$day")

    /**
     * Health Connect imports (plan §10, P3b; iOS `NaturalKeys.health…ID`): one per measure, day and
     * platform, so re-importing updates the same row, two Android phones share one, and an iPhone's
     * Apple Health row for the same day stays its own. The day is the row's `dayKey`.
     */
    const val HEALTH_CONNECT_PLATFORM = "healthConnect"
    const val APPLE_HEALTH_PLATFORM = "appleHealth"

    fun healthSampleId(typeId: String, day: String, platform: String = HEALTH_CONNECT_PLATFORM): String =
        NameBasedUuid.make(NAMESPACE, "health-sample|$typeId|$day|$platform")

    fun healthActivitySampleId(activityId: String, day: String, platform: String = HEALTH_CONNECT_PLATFORM): String =
        NameBasedUuid.make(NAMESPACE, "health-activity|$activityId|$day|$platform")

    fun healthFlowSampleId(day: String, platform: String = HEALTH_CONNECT_PLATFORM): String =
        NameBasedUuid.make(NAMESPACE, "health-flow|$day|$platform")

    /**
     * Her profile (plan R12, P1d): one per account, so its key has nothing in it. Every phone gives
     * it this id, and sync makes the profiles of all her phones one record.
     */
    val PROFILE_ID: String = NameBasedUuid.make(NAMESPACE, "user-profile")

    /** A profile as [profileKeptFirst] weighs it. */
    data class ProfileCandidate(val live: Boolean, val createdAt: Instant, val onId: Boolean, val id: String)

    /**
     * Which of two profiles is kept (iOS `NaturalKeys.profileKeptFirst`): a live one over a removed
     * one, then the older (the app shows the oldest live profile, so what she sees doesn't change),
     * then the one already on [PROFILE_ID], then a fixed order.
     */
    val profileKeptFirst: Comparator<ProfileCandidate> = compareByDescending<ProfileCandidate> { it.live }
        .thenBy { it.createdAt }
        .thenByDescending { it.onId }
        .thenBy { it.id }

    /** A record that shares a key with another, as [keptFirst] weighs it. */
    data class Candidate(val live: Boolean, val updatedAt: Instant, val onId: Boolean, val id: String)

    /**
     * Which of two records sharing a key is kept (iOS `NaturalKeys.keptFirst`): a live one over a
     * removed one (the screens show the live one, so what she sees doesn't change), then the one
     * changed last, then the one already on the key's id, then a fixed order.
     */
    val keptFirst: Comparator<Candidate> = compareByDescending<Candidate> { it.live }
        .thenByDescending { it.updatedAt }
        .thenByDescending { it.onId }
        .thenBy { it.id }
}
