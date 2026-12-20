package com.therecalibrationyears.keel.domain

/**
 * Opening her two databases at launch, and what happens when one won't open (port of iOS
 * `StoreOpening`, Keel/Persistence/KeelSchema.swift). Kept pure so every branch is tested
 * without a database (see `StoreOpeningTests`).
 *
 * Nothing here can remove her records. iOS opens both stores in one container and can't tell
 * which one failed, so it rebuilds the health store on any failure; Android opens them one at
 * a time, so the health database (re-importable from Health Connect) is rebuilt only when it is
 * the one that won't open, and a failure of her records never touches it.
 */
object StoreOpening {
    /** Why the databases couldn't be opened. Her records are still on the phone either way. */
    enum class Reason {
        /** The phone is (nearly) out of space, which stops a migration or a first write. */
        LOW_STORAGE,

        /** Anything else: a damaged file, a schema it can't migrate, one it can't read. */
        COULD_NOT_OPEN,
    }

    /** [detail] is the underlying error, for the log only. */
    data class Failure(val reason: Reason, val detail: String)

    sealed interface Outcome<out M, out H> {
        data class Opened<M, H>(val main: M, val health: H, val rebuiltHealthStore: Boolean) : Outcome<M, H>
        data class Failed(val failure: Failure) : Outcome<Nothing, Nothing>
    }

    /** Below this much free space a failed open is put down to storage (as iOS). */
    const val LOW_STORAGE_BYTES: Long = 200L * 1024 * 1024

    /**
     * Open her records, then the health database. A health database that won't open is
     * discarded and opened once more (empty, to be refilled from Health Connect); a second
     * failure is reported. Her records are only ever opened, never discarded.
     */
    fun <M, H> open(
        openMain: () -> M,
        openHealth: () -> H,
        closeMain: (M) -> Unit,
        discardHealthStore: () -> Unit,
        classify: (Exception) -> Reason,
    ): Outcome<M, H> {
        val main = try {
            openMain()
        } catch (e: Exception) {
            return Outcome.Failed(Failure(classify(e), e.toString()))
        }
        val first: Exception
        try {
            return Outcome.Opened(main, openHealth(), rebuiltHealthStore = false)
        } catch (e: Exception) {
            first = e
        }
        discardHealthStore()
        return try {
            Outcome.Opened(main, openHealth(), rebuiltHealthStore = true)
        } catch (second: Exception) {
            closeMain(main)
            // Discarding the health database frees space, so either attempt can be the one that
            // says storage.
            val lowStorage = classify(first) == Reason.LOW_STORAGE || classify(second) == Reason.LOW_STORAGE
            Outcome.Failed(Failure(if (lowStorage) Reason.LOW_STORAGE else Reason.COULD_NOT_OPEN, second.toString()))
        }
    }

    /**
     * Low storage if there's little free space, or if the error says the disk is full (SQLite
     * error 13, which Android raises as `SQLiteFullException`). [errorDescription] is the error
     * and its causes, class names included.
     */
    fun reason(errorDescription: String, availableBytes: Long?): Reason {
        if (availableBytes != null && availableBytes < LOW_STORAGE_BYTES) return Reason.LOW_STORAGE
        val text = errorDescription.lowercase()
        val diskFull = listOf("disk is full", "sqlitefullexception", "sqlite_full", "(code 13") // not-copy: SQLite error text
        return if (diskFull.any { it in text }) Reason.LOW_STORAGE else Reason.COULD_NOT_OPEN
    }
}
