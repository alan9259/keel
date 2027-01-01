package com.therecalibrationyears.keel.sync

/**
 * The one seam to a sync backend (plan §10; port of iOS `SyncProvider`). The engine talks only to
 * this; `FakeSyncProvider` (tests and the debug probe) and, from P3c, a Supabase provider implement
 * it. A provider is built only once she has chosen to sync, never in local-only mode (S17), and it
 * acts as her account: the server only ever shows it her rows.
 */
interface SyncProvider {
    /** `app_config`: the kill switch and the lowest app version allowed to sync. */
    suspend fun config(): SyncConfig

    /**
     * Upserts her rows into one table. Returns the rows the server stored, as stored (its time if
     * her clock was far ahead, and its `server_seq`). A row it dropped because it holds a newer one
     * isn't returned.
     */
    suspend fun push(table: String, records: List<RemoteRecord>): List<RemoteRecord>

    /** A pull page: her rows in one table after the cursor, in `server_seq` order, at most [limit]. */
    suspend fun pull(table: String, after: Long, limit: Int): List<RemoteRecord>

    /** Her rows with these ids, as the server holds them. */
    suspend fun fetch(table: String, ids: List<String>): List<RemoteRecord>

    /** `sync_counts()`: her live rows and tombstones in each table. */
    suspend fun counts(): Map<String, SyncCount>

    /** Health Connect imports: upsert, delete, and delete every one (her consent turned off). */
    suspend fun pushHealth(table: String, records: List<RemoteRecord>)
    suspend fun deleteHealth(table: String, ids: List<String>)
    suspend fun deleteAllHealth()

    /**
     * The `delete-account` function: her account and everything on the server. The ticket is a
     * random secret this phone keeps until the deletion is settled ([DeletionTicket]); the server
     * keeps its hash, so the phone can ask about it later without a session.
     */
    suspend fun deleteAccount(ticket: String)

    /**
     * The `deletion-status` function, which needs no session: whether the account a ticket was sent
     * for is gone. The only definitive answer to a deletion whose reply was lost, since a session
     * that can't be renewed looks the same whether the account went or not.
     */
    suspend fun deletionStatus(ticket: String): DeletionStatus
}

/** What the server knows of a deletion ticket (`deletion-status`; iOS `DeletionStatus`). */
enum class DeletionStatus(val raw: String) {
    /** The ticket's account is gone. */
    DELETED("deleted"),
    /** The request arrived and the account is still there (deleting it failed). */
    NOT_DELETED("not_deleted"),
    /** No request with this ticket arrived. */
    UNKNOWN("unknown"),
    /** The request arrived and the account is still there, but it may still be deleting: no answer yet. */
    PENDING("pending"),
    ;

    companion object {
        fun fromRaw(raw: String?): DeletionStatus? = entries.firstOrNull { it.raw == raw }
    }
}

/** A deletion ticket: 32 random bytes, base64url without padding (43 characters). */
object DeletionTicket {
    fun make(): String {
        val bytes = ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }
        return java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }
}

data class SyncConfig(val syncEnabled: Boolean, val minAppVersion: String) {
    /** Whether this app version may sync: the kill switch is off and it's at least the minimum. */
    fun allows(appVersion: String): Boolean = syncEnabled && compareVersions(appVersion, minAppVersion) >= 0

    companion object {
        /** Numeric, part by part ("1.10.0" after "1.9.0"), as iOS `compare(options: .numeric)`. */
        fun compareVersions(a: String, b: String): Int {
            val x = a.split(".").map { it.takeWhile(Char::isDigit).toIntOrNull() ?: 0 }
            val y = b.split(".").map { it.takeWhile(Char::isDigit).toIntOrNull() ?: 0 }
            for (i in 0 until maxOf(x.size, y.size)) {
                val c = (x.getOrNull(i) ?: 0).compareTo(y.getOrNull(i) ?: 0)
                if (c != 0) return c
            }
            return 0
        }
    }
}

data class SyncCount(val live: Int, val tombstones: Int)

/** Why a request failed (iOS `SyncError`). */
sealed class SyncError(message: String) : Exception(message) {
    /** No connection, or the server didn't answer. */
    class Offline : SyncError("offline") // not-copy: error
    /**
     * The server says her session is gone (signed out elsewhere, revoked, or the account deleted), or
     * there's none: she signs in again. Never "can't renew it right now", which is [Offline]; and never
     * proof the account was deleted, which only `deletionStatus` gives (P3c review).
     */
    class SignedOut : SyncError("signed out") // not-copy: error
    /** Making an account: the server wants a stronger password. */
    class WeakPassword : SyncError("weak password") // not-copy: error
    /** A deletion she asked for may still be running on the server: no answer yet, for a while. */
    class NotSettled : SyncError("not settled") // not-copy: error
    /** Another leaving action (Stop syncing, Delete account, Keep my account) is under way. */
    class AlreadyLeaving : SyncError("already leaving") // not-copy: error
    /** Keep my account with no deletion pending (another action settled it meanwhile). */
    class NothingPending : SyncError("nothing pending") // not-copy: error
    /** The server refused the request. */
    class Refused(reason: String) : SyncError(reason)
}
