package com.therecalibrationyears.keel.sync

/**
 * A [SyncProvider] over [FakeSyncServer], signed in as one account (plan P3b, L4; port of iOS
 * `FakeSyncProvider`). Every row goes through [SyncWire] both ways, as it will to the real server,
 * and the server's rules decide what's kept. Tests can take it offline, cut it off part way (a
 * killed app or lost signal), or run an edit while a push is on its way. Debug builds only.
 */
class FakeSyncProvider(val server: FakeSyncServer, val account: String) : SyncProvider {
    /** No connection: every request fails. */
    @Volatile var offline = false
    /** The server says her session is gone: every request that needs one fails as signed out. */
    @Volatile var signedOut = false
    /** Runs after the server deleted the account, before the reply: throw to lose the reply. */
    var afterDeleteAccount: (suspend () -> Unit)? = null
    /** The server records the ticket, fails to delete, and says so (`delete-account`'s 409). */
    @Volatile var refuseDeletion = false
    /** The server records the ticket, fails to delete, and the reply is lost. */
    @Volatile var loseReplyAfterRecording = false
    /** `deletion-status` fails without an answer (the function missing, a garbled reply). */
    @Volatile var statusFails = false
    /** `deletion-status` answers "pending": the deletion may still be running. */
    @Volatile var statusPending = false
    /** Requests that may still succeed; the next one fails, and every one after (S2). */
    @Volatile var requestsLeft: Int? = null
    /** Runs while a push is on its way, after the server has stored it (S4: an edit made then). */
    var duringPush: (suspend () -> Unit)? = null
    /** Runs while a health push is on its way, after the server has stored it (a switch turned then). */
    var duringHealthPush: (suspend () -> Unit)? = null
    /** Runs while a health deletion is on its way, after the server has done it (a removal made then). */
    var duringHealthDelete: (suspend () -> Unit)? = null
    /** Runs after each table's pull page, with the table: another phone writing in between. */
    var afterPullPage: (suspend (String) -> Unit)? = null
    /** Every request made, in order ("push check_ins", "pull medications", …). */
    val requests: List<String> get() = synchronized(made) { made.toList() }
    private val made = mutableListOf<String>()

    private fun request(name: String) {
        if (offline) throw SyncError.Offline()
        if (signedOut) throw SyncError.SignedOut()
        requestsLeft?.let { left ->
            if (left <= 0) throw SyncError.Offline()
            requestsLeft = left - 1
        }
        synchronized(made) { made += name }
    }

    private fun records(rows: List<SyncRow>, table: String) = rows.map { SyncWire.record(it, table) }

    override suspend fun config(): SyncConfig {
        request("config")
        return SyncConfig(server.syncEnabled, server.minAppVersion)
    }

    override suspend fun push(table: String, records: List<RemoteRecord>): List<RemoteRecord> {
        request("push $table")
        val stored = server.upsert(table, records.map(SyncWire::row), account)
        duringPush?.invoke()
        return records(stored, table)
    }

    override suspend fun pull(table: String, after: Long, limit: Int): List<RemoteRecord> {
        request("pull $table")
        val page = records(server.rows(table, after, account, limit), table)
        afterPullPage?.invoke(table)
        return page
    }

    override suspend fun fetch(table: String, ids: List<String>): List<RemoteRecord> {
        request("fetch $table")
        return records(server.rows(table, ids, account), table)
    }

    override suspend fun counts(): Map<String, SyncCount> {
        request("counts")
        return server.counts(account).associate { it.table to SyncCount(it.live, it.tombstones) }
    }

    override suspend fun pushHealth(table: String, records: List<RemoteRecord>) {
        request("push $table")
        server.upsert(table, records.map(SyncWire::row), account)
        duringHealthPush?.invoke()
    }

    override suspend fun deleteHealth(table: String, ids: List<String>) {
        request("delete $table")
        server.delete(table, ids, account)
        duringHealthDelete?.invoke()
    }

    override suspend fun deleteAllHealth() {
        request("delete all health")
        SyncTables.health.forEach { server.deleteAll(it.name, account) }
        duringHealthDelete?.invoke()
    }

    override suspend fun deleteAccount(ticket: String) {
        request("delete account")
        if (refuseDeletion || loseReplyAfterRecording) {
            server.recordTicketOnly(ticket, account)
            if (loseReplyAfterRecording) throw SyncError.Offline()
            throw SyncError.Refused("not_deleted") // not-copy: error
        }
        server.deleteAccount(account, ticket)
        afterDeleteAccount?.invoke()
    }

    /** No session needed, so only the connection matters. */
    override suspend fun deletionStatus(ticket: String): DeletionStatus {
        if (offline) throw SyncError.Offline()
        if (statusFails) throw SyncError.Refused("deletion-status: 404") // not-copy: error
        if (statusPending) return DeletionStatus.PENDING
        synchronized(made) { made += "deletion status" }
        return server.deletionStatus(ticket)
    }
}
