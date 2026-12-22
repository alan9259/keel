package com.therecalibrationyears.keel.data

import com.therecalibrationyears.keel.data.db.DeviceStateDao
import com.therecalibrationyears.keel.data.db.DeviceStateEntity
import com.therecalibrationyears.keel.data.db.UserProfileDao
import com.therecalibrationyears.keel.data.db.UserProfileEntity
import com.therecalibrationyears.keel.domain.Hysterectomy
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.domain.Pathway
import java.time.Instant
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Port of iOS `UserRepository` (Keel/Persistence/Repositories/UserRepository.swift): her profile,
 * and this phone's own state beside it ([DeviceStateEntity], plan R5). Writes are serialised so two
 * quick taps can never create two profiles.
 */
class UserRepository(
    private val dao: UserProfileDao,
    private val deviceState: DeviceStateDao,
    private val ownerId: suspend () -> String,
    private val clock: KeelClock,
    private val device: DeviceContext.Source,
) {
    private val writes = Mutex()

    suspend fun currentProfile(): UserProfileEntity? = dao.current()

    fun observeCurrentProfile(): Flow<UserProfileEntity?> = dao.observeCurrent()

    suspend fun upsertProfile(firstName: String, email: String?, appleUserID: String?): UserProfileEntity =
        writes.withLock {
            val now = clock.now()
            val existing = dao.current()
            val profile = existing?.copy(
                firstName = firstName,
                email = email ?: existing.email,
                appleUserID = appleUserID ?: existing.appleUserID,
            )?.touched(now)
                ?: newProfile(firstName, now).copy(email = email, appleUserID = appleUserID)
            stamped(profile).also { dao.upsert(it) }
        }

    /**
     * Save the basic details she edits on the Profile screen. Optional fields are written
     * exactly as given (null clears them), so the form is the source of truth; a blank first
     * name is ignored so she's never left unnamed.
     */
    suspend fun updateBasicInfo(
        firstName: String, lastName: String?, birthYear: Int?, mobile: String?, email: String?,
    ): UserProfileEntity = writes.withLock {
        val now = clock.now()
        val name = firstName.trim().ifEmpty { null }
        val base = dao.current() ?: newProfile(name ?: DEFAULT_FIRST_NAME, now)
        val profile = base.copy(
            firstName = name ?: base.firstName,
            lastName = lastName, birthYear = birthYear, mobile = mobile, email = email,
        ).touched(now)
        stamped(profile).also { dao.upsert(it) }
    }

    suspend fun setPathway(pathway: Pathway) = writes.withLock {
        val profile = dao.current() ?: return@withLock
        dao.upsert(profile.copy(pathwayRaw = pathway.raw).touched(clock.now()))
    }

    /** Her own note for when periods no longer apply (trimmed; blank clears it). */
    suspend fun setPeriodsNotApplicableReason(reason: String?) = writes.withLock {
        val profile = dao.current() ?: return@withLock
        dao.upsert(profile.copy(periodsNotApplicableReason = reason?.trim()?.ifEmpty { null }).touched(clock.now()))
    }

    /** Her hysterectomy answer (null clears it). The year is kept only for a "yes" answer. */
    suspend fun setHysterectomy(answer: Hysterectomy?, year: Int?) = writes.withLock {
        val profile = dao.current() ?: return@withLock
        dao.upsert(
            profile.copy(hysterectomyRaw = answer?.raw, hysterectomyYear = if (answer?.allowsYear == true) year else null)
                .touched(clock.now()),
        )
    }

    /** Profiles from earlier builds go on the id every phone gives hers, one per account ([NaturalKeyMerge.profiles], plan P1d). */
    suspend fun giveProfileItsId() = writes.withLock {
        val plan = NaturalKeyMerge.profiles(dao.all())
        if (plan.changesAnything) dao.renumber(plan.deleted, plan.renumbered)
    }

    // This phone ([DeviceStateEntity])

    suspend fun healthConnected(): Boolean = deviceState.get()?.healthConnected == true

    fun observeHealthConnected(): Flow<Boolean> = deviceState.observe().map { it?.healthConnected == true }

    suspend fun onboardingCompletedAt(): Instant? = deviceState.get()?.onboardingCompletedAt

    fun observeOnboarded(): Flow<Boolean> = deviceState.observe().map { it?.onboardingCompletedAt != null }

    /** Her Connect (or Disconnect) for Health Connect on this phone. Not her profile's, so it doesn't mark it for upload. */
    suspend fun setHealthConnected(connected: Boolean) = writes.withLock {
        deviceState.upsert((deviceState.get() ?: DeviceStateEntity()).copy(healthConnected = connected))
    }

    /** Record that she finished onboarding on this phone; keeps the first date. */
    suspend fun markOnboardingCompleted(at: Instant = clock.now()) = writes.withLock {
        val state = deviceState.get() ?: DeviceStateEntity()
        if (state.onboardingCompletedAt != null) return@withLock
        deviceState.upsert(state.copy(onboardingCompletedAt = at))
    }

    private suspend fun newProfile(firstName: String, now: Instant) = UserProfileEntity(
        id = NaturalKeys.PROFILE_ID,
        firstName = firstName,
        trackingStartDate = now,
        ownerID = ownerId(),
        createdAt = now,
        updatedAt = now,
    )

    /**
     * Record her region from the phone's settings, refreshed whenever she saves her details. The
     * phone's other details aren't stored on her profile (plan R5): a backup writes the current ones.
     */
    private fun stamped(profile: UserProfileEntity): UserProfileEntity = profile.copy(region = device.current().region)

    companion object {
        /** What Keel calls her when she leaves the first name blank (iOS uses the same word). */
        const val DEFAULT_FIRST_NAME = "there"
    }
}
