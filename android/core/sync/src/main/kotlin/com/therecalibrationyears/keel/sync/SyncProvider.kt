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

    /** The `delete-account` function: her account and everything on the server. */
    suspend fun deleteAccount()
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
     * Her session is gone and can't be renewed (signed out, or the account no longer exists): she
     * signs in again, or, if she asked to delete the account, it's done.
     */
    class SignedOut : SyncError("signed out") // not-copy: error
    /** The server refused the request. */
    class Refused(reason: String) : SyncError(reason)
}
