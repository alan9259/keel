package com.therecalibrationyears.keel.data.sync

import android.util.Log
import androidx.room.withTransaction
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.data.db.RowCounts
import com.therecalibrationyears.keel.domain.KeelClock
import com.therecalibrationyears.keel.domain.NaturalKeys
import com.therecalibrationyears.keel.sync.DeletionStatus
import com.therecalibrationyears.keel.sync.DeletionTicket
import com.therecalibrationyears.keel.sync.HealthUploadQueue
import com.therecalibrationyears.keel.sync.RecordType
import com.therecalibrationyears.keel.sync.RemoteRecord
import com.therecalibrationyears.keel.sync.SyncCount
import com.therecalibrationyears.keel.sync.SyncCursors
import com.therecalibrationyears.keel.sync.SyncError
import com.therecalibrationyears.keel.sync.SyncMode
import com.therecalibrationyears.keel.sync.SyncProvider
import com.therecalibrationyears.keel.sync.SyncTables
import java.time.Instant
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Sync between this phone's records and her account (plan §5, §10, P3b; port of iOS `SyncEngine`).
 * It knows nothing of the backend: it pushes her changed rows through a [SyncProvider], pulls
 * everyone else's, and checks the server's counts. Screens and repositories never wait on it: they
 * read and write the local records as in local-only mode.
 *
 * In local-only mode it does nothing and builds nothing: no provider, no request (S17, §11).
 * Signed in, one [syncNow]:
 * 1. reads `app_config`: with the kill switch on, or this version below the minimum, it pauses,
 *    sends nothing and deletes nothing, and keeps the queue (S11);
 * 2. pushes her pending rows table by table in upload order, in batches, marking each batch sent as
 *    it returns, so a killed app or lost signal resumes where it stopped (S2). A row she changed
 *    while its batch was on its way stays pending (R8, S4). A row the server dropped for a newer
 *    copy brings that copy back;
 * 3. pulls every table after its cursor (`server_seq`, R3), a page at a time, children before
 *    parents so a link's check-in or medicine always comes with it, and applies them by last write
 *    wins ([RemoteApplier]); then reminders and insights refresh ([afterPull], S6, S18);
 * 4. backs up her Health Connect imports if she chose to, and deletes the ones she removed (S14);
 * 5. while uploading, compares the server's counts with hers, and only on a match is she backed up
 *    (§5 step 6).
 *
 * One pass at a time; stopping, signing out and deleting the account wait for a pass to end.
 */
class SyncEngine(
    private val main: MainDatabase,
    private val health: HealthDatabase,
    /** Builds the backend for her account, the first time a signed-in pass needs it. Null: this build has none (every release build until P3c). */
    private val makeProvider: ((String) -> SyncProvider)?,
    private val appVersion: () -> String,
    private val clock: KeelClock,
) {
    /** After a pull changed her records: reminders and insights (plan §10). */
    @Volatile var afterPull: suspend (RemoteApplier.Outcome) -> Unit = {}
    /** Rows per push request. */
    @Volatile var batchSize = 200
    /** Rows per pull page: the Data API's max rows, so a shorter page is the last (P2). */
    @Volatile var pageSize = 1000

    /** The backend, once a signed-in pass needed it. */
    @Volatile var provider: SyncProvider? = null
        private set
    /** Providers built so far. Local-only mode never builds one (S17). */
    @Volatile var providersBuilt = 0
        private set
    @Volatile var lastReport: SyncReport? = null
        private set

    private val passes = Mutex()
    private val states = main.deviceState()

    val isSyncing: Boolean get() = passes.isLocked

    // State

    suspend fun mode(): SyncMode = SyncMode.fromRaw(states.get()?.syncModeRaw)

    fun observeMode(): Flow<SyncMode> = states.observe().map { SyncMode.fromRaw(it?.syncModeRaw) }.distinctUntilChanged()

    /** What Back up and sync shows, as it changes: from local-only on a fresh install with no record yet. */
    fun observeState(): Flow<SyncState> = combine(states.observe(), sessionLost, leavingState) { state, lost, leaving ->
        val mode = SyncMode.fromRaw(state?.syncModeRaw)
        val queue = HealthUploadQueue.of(state?.healthDeletionsJSON)
        SyncState(
            mode, state?.healthUploadOn ?: false, state?.lastSyncedAt, state?.deletionTicket != null, lost && mode.isSignedIn,
            healthDeletionQueued = queue.deleteAll || queue.ids.values.any { it.isNotEmpty() },
            leaving = leaving,
        )
    }.distinctUntilChanged()

    /**
     * The last pass found her session gone (signed out elsewhere, revoked, or the account deleted from
     * another phone): she signs in again to carry on ([sessionRenewed]). Not kept: the next launch's
     * first pass finds it again.
     */
    private val sessionLost = MutableStateFlow(false)

    /** She signed in again after her session was lost: only to the account this phone syncs with. */
    suspend fun sessionRenewed(account: String) {
        if (account.lowercase() != accountId()) throw SyncError.Refused("another account") // not-copy: error
        sessionLost.value = false
    }

    /** Her account while she's signed in: the owner new rows get. */
    suspend fun accountId(): String? = states.get()?.takeIf { SyncMode.fromRaw(it.syncModeRaw).isSignedIn }?.accountID

    suspend fun healthUploadOn(): Boolean = states.get()?.healthUploadOn ?: false

    suspend fun lastSyncedAt(): Instant? = states.get()?.lastSyncedAt

    /** Emits when any of her synced tables changes (the app asks for a pass soon after, while she's signed in). */
    fun changes(): Flow<Set<String>> = main.invalidationTracker.createFlow(
        "user_profile", "check_in", "symptom", "symptom_choice", "check_in_symptom", "cycle_entry", "medication", // not-copy: tables
        "medication_log", "activity_log", emitInitialState = false, // not-copy: tables
    )

    /** Moves the mode along [event]'s path, if it has one from here. Call inside a transaction. */
    private suspend fun move(event: SyncMode.Event) {
        states.ensure()
        val next = mode().after(event) ?: return
        states.setSyncMode(next.raw)
    }

    // Her choices

    /** She chose Back up and sync (§5 step 1); she signs in next. */
    suspend fun chooseToSync() = main.withTransaction { move(SyncMode.Event.CHOOSE_TO_SYNC) }

    suspend fun cancelConnecting() = main.withTransaction {
        if (mode() == SyncMode.CONNECTING) move(SyncMode.Event.CANCEL)
    }

    /**
     * She signed in (§5 steps 2 and 3): her rows move to her account, keeping their edit times (R9),
     * all queued for upload (R14), and the pull starts from the beginning. Her records in one
     * transaction; her Health Connect imports (their own database) first.
     */
    suspend fun signedIn(account: String) {
        if (account.isEmpty() || mode() != SyncMode.CONNECTING) return
        // Lower case, as the server writes `owner_id`, so the rows a pull brings and hers are one owner.
        val account = account.lowercase()
        val signedIn = main.withTransaction {
            if (mode() != SyncMode.CONNECTING) return@withTransaction false
            states.setAccount(account)
            move(SyncMode.Event.SIGNED_IN)
            OwnershipMigration.adopt(account, main)
            true
        }
        // After her account is recorded, so an import from now on takes it; one that raced this is a
        // stray, which every pass moves too.
        if (signedIn) {
            health.sync().adopt(account)
            sessionLost.value = false
        }
    }

    /**
     * Her Health Connect imports back up from this phone, or stop (plan §6, S14). Turned on, every
     * one is queued; turned off, nothing more is sent and the server's copies are deleted on the next
     * sync (all of them, from every phone: the consent is hers). Turning it back on before that sync
     * keeps the deletion: it runs before anything uploads, so rows removed meanwhile go too.
     */
    suspend fun setHealthUpload(on: Boolean) {
        states.ensure()
        if (healthUploadOn() == on) return
        if (on) {
            health.sync().queueEverything()
            states.setHealthUpload(true, states.get()?.healthDeletionsJSON)
        } else {
            states.setHealthUpload(false, HealthUploadQueue(deleteAll = true).json)
        }
    }

    /**
     * Her changes not yet on the server: what signing out would lose (D5, S12). Health Connect
     * deletions still to send count too (her consent withdrawn, a row removed): signing out drops them.
     */
    suspend fun unsentCount(): Int {
        val state = states.get() ?: return 0
        val account = state.accountID ?: return 0
        var count = Tables.entries.sumOf { it.pending(main, account).size }
        if (state.healthUploadOn) count += Tables.health.sumOf { it.pending(health, account).size }
        val queue = HealthUploadQueue.of(state.healthDeletionsJSON)
        count += queue.ids.values.sumOf { it.size } + (if (queue.deleteAll) 1 else 0)
        return count
    }

    sealed class SignOutResult {
        object SignedOut : SignOutResult()
        /** Rows haven't reached the server; she confirms losing them, or waits (D5, S12). */
        data class UnsentRows(val count: Int) : SignOutResult()
    }

    /**
     * Sign out (D5): her data leaves this phone (it's safe on the server), after a warning when
     * something hasn't uploaded. [erase] clears the phone, as Delete all my data does.
     */
    suspend fun signOut(confirmingLoss: Boolean, erase: suspend () -> Unit): SignOutResult = passes.withLock {
        val unsent = unsentCount()
        if (unsent > 0 && !confirmingLoss) return@withLock SignOutResult.UnsentRows(unsent)
        erase()
        leaveLocally()
        SignOutResult.SignedOut
    }

    /**
     * Stop syncing (D10, S16): the account and the server copy go, this phone keeps everything and
     * is local-only again. Needs the server; offline it throws and changes nothing.
     */
    suspend fun stopSyncing() = oneAtATime {
        deleteTheAccount()
        leaveLocally()
    }

    /**
     * Asks the server to delete her account, with a ticket kept from before the request goes until the
     * outcome is known. Returns once the account is gone; throws, leaving sync as it was, otherwise. A
     * lost reply keeps the ticket, and passes wait. If the retry finds no session (the account's
     * sessions go with it, but so do revoked ones), only the server's answer about the ticket counts:
     * gone, and it's done; still there, and she signs in again. A session that can't be renewed right
     * now is offline, and settles nothing (P3c review).
     */
    private suspend fun deleteTheAccount() {
        val provider = signedInProvider()
        val earlier = states.get()?.deletionTicket
        val ticket = earlier ?: DeletionTicket.make().also { states.setDeletionTicket(it) }
        try {
            provider.deleteAccount(ticket)
        } catch (e: SyncError.SignedOut) {
            // No session to ask with. If an earlier request with this ticket may have arrived, ask
            // whether its account is gone; offline, that throws and the ticket stays.
            if (earlier != null && askAbout(ticket, provider) == DeletionStatus.DELETED) return
            states.setDeletionTicket(null)
            sessionLost.value = true
            throw e
        } catch (e: SyncError.Offline) {
            throw e   // the request may have reached the server: the ticket stays
        } catch (e: CancellationException) {
            throw e   // so may this
        } catch (e: Exception) {
            states.setDeletionTicket(null)   // the server answered, and nothing was deleted
            throw e
        }
    }

    /**
     * The server's answer about a ticket. Anything but an answer (no connection, the function missing,
     * a garbled reply) is offline: the outcome is still unknown (P3c, third review).
     */
    private suspend fun askAbout(ticket: String, provider: SyncProvider): DeletionStatus {
        val status = try {
            provider.deletionStatus(ticket)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            throw SyncError.Offline()
        }
        // "Pending": the server answered, but the deletion may still be running (fourth, fifth reviews).
        if (status == DeletionStatus.PENDING) throw SyncError.NotSettled()
        return status
    }

    /**
     * She changed her mind about a deletion that hasn't been settled ("Keep my account"; iOS
     * `keepAccount`). The server says whether it happened: if it didn't, the ticket goes and backups
     * start again (false); if it did, there's no account to keep, and this phone leaves sync keeping
     * everything (true). No answer throws offline and changes nothing.
     */
    suspend fun keepAccount(): Boolean = oneAtATime {
        // Nothing pending (another action settled it meanwhile): nothing to keep, and no claim.
        val ticket = states.get()?.deletionTicket ?: throw SyncError.NothingPending()
        if (askAbout(ticket, signedInProvider()) == DeletionStatus.DELETED) {
            leaveLocally()
            true
        } else {
            states.setDeletionTicket(null)
            false
        }
    }

    /**
     * One leaving action at a time, refused rather than queued (iOS `oneAtATime`): a second one
     * waiting for the first would run against what the first left, a deleted account included, and
     * say something untrue (sixth review).
     */
    private val leavingNow = java.util.concurrent.atomic.AtomicBoolean(false)
    /** The same, observed: a screen she comes back to knows one is under way (seventh review). */
    private val leavingState = MutableStateFlow(false)

    private suspend fun <T> oneAtATime(work: suspend () -> T): T {
        if (!leavingNow.compareAndSet(false, true)) throw SyncError.AlreadyLeaving()
        leavingState.value = true
        try {
            return passes.withLock { work() }
        } finally {
            leavingNow.set(false)
            leavingState.value = false
        }
    }

    /**
     * Her session is gone and Keel can't tell whether her account is (it may have been deleted from
     * another phone): this phone stops syncing and keeps everything (iOS `leaveWithoutAccount`). If
     * the account still exists, its copy stays there until she signs in and deletes it. Without this,
     * her only way out was Sign out, which erases the phone (P3c, third review).
     */
    suspend fun leaveWithoutAccount() = oneAtATime {
        if (!mode().isSignedIn || !sessionLost.value) throw SyncError.Refused("her session is fine") // not-copy: error
        if (states.get()?.deletionTicket != null) throw SyncError.Refused("a deletion isn't settled") // not-copy: error
        leaveLocally()
    }

    /**
     * Delete account (D14, S13): the account, the server copy, then this phone's data, back to
     * onboarding. Offline it throws and deletes nothing.
     */
    suspend fun deleteAccount(erase: suspend () -> Unit) = oneAtATime {
        deleteTheAccount()
        erase()
        leaveLocally()
    }

    private suspend fun signedInProvider(): SyncProvider {
        val account = accountId() ?: throw SyncError.Refused("not signed in") // not-copy: error
        return provider(account) ?: throw SyncError.Refused("no backend in this build") // not-copy: error
    }

    /** Back to local-only. Her rows keep their owner and are queued, so if she signs in again they all upload (R14). */
    private suspend fun leaveLocally() {
        states.leaveSync()
        provider = null
        sessionLost.value = false
    }

    private fun provider(account: String): SyncProvider? {
        provider?.let { return it }
        val make = makeProvider ?: return null
        providersBuilt += 1
        return make(account).also { provider = it }
    }

    // Sync

    /**
     * One pass (see the class comment). Null when it didn't run: local-only, connecting, no backend
     * in this build, a pass already running, or a deletion she asked for not settled (nothing more
     * goes up to an account she asked to delete). Failures are logged, never thrown: whatever wasn't
     * sent stays queued for the next pass.
     */
    suspend fun syncNow(): SyncReport? {
        if (!passes.tryLock()) return null
        try {
            if (!mode().isSignedIn) return null
            val saved = states.get() ?: return null
            if (saved.deletionTicket != null) return null
            val account = saved.accountID ?: return null
            val provider = provider(account) ?: return null
            val report = SyncReport()
            try {
                val config = provider.config()
                if (!config.allows(appVersion())) {
                    main.withTransaction { move(SyncMode.Event.KILL_SWITCH_ON) }
                    Log.i(TAG, "Sync paused by the server (kill switch or minimum version).") // not-copy: log
                    return finish(report)
                }
                if (mode() == SyncMode.PAUSED) main.withTransaction { move(SyncMode.Event.KILL_SWITCH_OFF) }
                push(provider, account, report)
                pull(provider, account, report)
                syncHealth(provider, account, report)
                if (mode() == SyncMode.UPLOADING) {
                    val verified = countsMatch(provider, account)
                    report.verified = verified
                    if (verified) main.withTransaction { move(SyncMode.Event.COUNTS_MATCHED) }
                }
                states.setLastSyncedAt(clock.now())
                sessionLost.value = false
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e is SyncError.SignedOut) sessionLost.value = true
                report.failure = e.message ?: e.toString()
                Log.e(TAG, "Sync stopped: ${report.failure}") // not-copy: log
            }
            return finish(report)
        } finally {
            passes.unlock()
        }
    }

    private suspend fun finish(report: SyncReport): SyncReport {
        report.mode = mode()
        lastReport = report
        return report
    }

    private suspend fun push(provider: SyncProvider, account: String, report: SyncReport) {
        val dropped = linkedMapOf<String, MutableList<String>>()
        // Every table's rows from one snapshot, before the first request: a check-in and its link
        // saved while check-ins are on their way both wait for the next pass, never the link alone.
        val pending = main.withTransaction {
            OwnershipMigration.adoptStrays(account, main)
            Tables.entries.map { it to it.pending(main, account) }
        }
        for ((table, rows) in pending) {
            for (batch in rows.chunked(batchSize)) {
                val stored = provider.push(table.name, batch).groupBy { it.id }.mapValues { it.value.first() }
                // The checkpoint: this batch is done. R8: a row she changed while it was on its way
                // stays queued with her change (the update only matches the time that was sent).
                main.withTransaction {
                    for (sent in batch) {
                        val kept = stored[sent.id]
                        if (kept == null) {
                            // The server kept a newer copy. It's fetched and applied below, which marks
                            // the row synced (or leaves an edit she made since to go up). Not marked
                            // here, so a fetch that's cut off loses nothing: it's sent again next pass.
                            dropped.getOrPut(table.name) { mutableListOf() } += sent.id
                            report.dropped += 1
                            continue
                        }
                        // The server's time if her clock was far ahead (plan §10).
                        if (table.markSent(main, sent.id, sent.updatedAt, kept.updatedAt)) report.pushed += 1
                    }
                }
            }
        }
        // The server kept a newer copy than hers: bring it here, so the two agree.
        for ((table, ids) in dropped) {
            val outcome = RemoteApplier(main, clock, RemoteApplier.Mode.Pull(account)).apply(provider.fetch(table, ids))
            report.applied += outcome.applied
            if (outcome.applied > 0) afterPull(outcome)
        }
    }

    private suspend fun pull(provider: SyncProvider, account: String, report: SyncReport) {
        var cursors = SyncCursors.of(states.get()?.syncCursorsJSON)
        val pulled = mutableListOf<RemoteRecord>()
        // Children first: a link's check-in or medicine commits before the link on the phone that
        // wrote them, so pulling parents last brings every parent a pulled link points at.
        for (table in SyncTables.entries.reversed()) {
            var cursor = cursors[table.name]
            while (true) {
                val page = provider.pull(table.name, cursor, pageSize)
                pulled += page
                page.mapNotNull { it.serverSeq }.maxOrNull()?.let { cursor = maxOf(cursor, it) }
                if (page.size < pageSize) break
            }
            cursors = cursors.with(table.name, cursor)
        }
        report.pulled = pulled.size
        // The cursors go in the same transaction as the rows they cover.
        val outcome = RemoteApplier(main, clock, RemoteApplier.Mode.Pull(account)).apply(pulled) { states.setCursors(cursors.json) }
        report.applied += outcome.applied
        report.unlinked += outcome.unlinked
        if (outcome.unlinked > 0) Log.e(TAG, "Pulled ${outcome.unlinked} link(s) whose check-in, symptom or medicine isn't here.") // not-copy: log
        if (outcome.applied > 0) afterPull(outcome)
    }

    private suspend fun syncHealth(provider: SyncProvider, account: String, report: SyncReport) {
        health.sync().adoptStrays(account)
        sendHealthDeletions(provider, report)
        if (healthUploadOn()) {
            upload@ for (table in Tables.health) {
                for (batch in table.pending(health, account).chunked(batchSize)) {
                    provider.pushHealth(table.name, batch)
                    // She turned the backup off (or off and on again) while this was on its way:
                    // nothing more goes up, and nothing is marked sent, since the deletion she asked
                    // for is still to come.
                    val state = states.get()
                    if (state?.healthUploadOn != true || HealthUploadQueue.of(state.healthDeletionsJSON).deleteAll) break@upload
                    health.withTransaction {
                        for (row in batch) if (table.markSent(health, row.id, row.updatedAt)) report.healthPushed += 1
                    }
                }
            }
        }
        // A deletion queued while this pass ran (her consent withdrawn, a row removed) goes now, not
        // at some later pass.
        if (!HealthUploadQueue.of(states.get()?.healthDeletionsJSON).isEmpty) sendHealthDeletions(provider, report)
    }

    /** Sends the queued Health Connect deletions, then takes off only what it sent. */
    private suspend fun sendHealthDeletions(provider: SyncProvider, report: SyncReport) {
        val queue = HealthUploadQueue.of(states.get()?.healthDeletionsJSON)
        if (queue.isEmpty) return
        if (queue.deleteAll) {
            provider.deleteAllHealth()
            report.healthDeletedAll = true
        }
        val sent = mutableMapOf<String, List<String>>()
        for ((table, ids) in queue.ids) {
            if (ids.isEmpty()) continue
            provider.deleteHealth(table, ids)
            report.healthDeleted += ids.size
            sent[table] = ids
        }
        // The server has none of her health rows now: every one here goes up again if she backs
        // them up (turning it back on queued them, but a pass may have marked some sent).
        if (queue.deleteAll) health.sync().queueEverything()
        // A row removed and imported again while its deletion waited (the same key, so the same id)
        // has just been deleted on the server: it goes up again.
        health.sync().queueIds(sent.values.flatten())
        states.healthDeletionsSent(queue.deleteAll, sent)
    }

    /** §5 step 6: the server's live rows and tombstones per table against hers. */
    private suspend fun countsMatch(provider: SyncProvider, account: String): Boolean {
        val server = provider.counts()
        for (table in Tables.entries) {
            val mine = table.count(main, account)
            val theirs = server[table.name] ?: SyncCount(0, 0)
            if (mine != theirs) {
                Log.e(TAG, "Counts differ for ${table.name}: phone ${mine.live}+${mine.tombstones}, server ${theirs.live}+${theirs.tombstones}") // not-copy: log
                return false
            }
        }
        return true
    }

    /** Her counts for one account, table by table, as [countsMatch] sees them. */
    suspend fun counts(account: String): Map<String, SyncCount> = Tables.entries.associate { it.name to it.count(main, account) }

    private companion object {
        const val TAG = "KeelSync" // not-copy: log tag
    }
}

/**
 * The engine's state as a screen shows it: [deletionPending] while a deletion she asked for isn't
 * settled, [needsSignIn] once a pass has found her session gone.
 */
data class SyncState(
    val mode: SyncMode,
    val healthUploadOn: Boolean,
    val lastSyncedAt: Instant?,
    val deletionPending: Boolean = false,
    val needsSignIn: Boolean = false,
    /** Health Connect deletions she asked for that haven't reached the server. */
    val healthDeletionQueued: Boolean = false,
    /** A leaving action (Stop syncing, Delete account, Keep my account) is under way. */
    val leaving: Boolean = false,
)

/** What one pass did. */
data class SyncReport(
    var pushed: Int = 0,
    /** Rows the server already had a newer copy of. */
    var dropped: Int = 0,
    var pulled: Int = 0,
    /** Pulled rows that changed this phone. */
    var applied: Int = 0,
    var unlinked: Int = 0,
    var healthPushed: Int = 0,
    var healthDeleted: Int = 0,
    var healthDeletedAll: Boolean = false,
    /** Whether the counts matched, when they were checked (while uploading). */
    var verified: Boolean? = null,
    var failure: String? = null,
    var mode: SyncMode = SyncMode.LOCAL_ONLY,
)

/** Each synced table: its pending rows, marking one sent, and its counts, for one account (iOS `SyncModels`). */
internal object Tables {
    class Entry(
        val name: String,
        val pending: suspend (MainDatabase, String) -> List<RemoteRecord>,
        private val sent: suspend (MainDatabase, String, Instant, Instant) -> Int,
        private val counted: suspend (MainDatabase, String) -> RowCounts,
    ) {
        /** Marks the row synced with [kept]'s time, only if it still has [sentAt] (R8). */
        suspend fun markSent(main: MainDatabase, id: String, sentAt: Instant, kept: Instant): Boolean = sent(main, id, sentAt, kept) > 0
        suspend fun count(main: MainDatabase, account: String): SyncCount = counted(main, account).let { SyncCount(it.live, it.tombstones) }
    }

    class Health(
        val name: String,
        val pending: suspend (HealthDatabase, String) -> List<RemoteRecord>,
        private val sent: suspend (HealthDatabase, String, Instant) -> Int,
    ) {
        suspend fun markSent(health: HealthDatabase, id: String, sentAt: Instant): Boolean = sent(health, id, sentAt) > 0
    }

    /** Her entries in upload order ([SyncTables.entries]). */
    val entries: List<Entry> = listOf(
        Entry(RecordType.PROFILE, { m, a -> m.sync().pendingProfiles(a).map { it.toRemoteRecord() } }, { m, id, s, k -> m.sync().sentProfile(id, s, k) }, { m, a -> m.sync().countProfiles(a) }),
        Entry(RecordType.SYMPTOM, { m, a -> m.sync().pendingSymptoms(a).map { it.toRemoteRecord() } }, { m, id, s, k -> m.sync().sentSymptom(id, s, k) }, { m, a -> m.sync().countSymptoms(a) }),
        Entry(RecordType.SYMPTOM_CHOICE, { m, a -> m.sync().pendingSymptomChoices(a).map { it.toRemoteRecord() } }, { m, id, s, k -> m.sync().sentSymptomChoice(id, s, k) }, { m, a -> m.sync().countSymptomChoices(a) }),
        Entry(RecordType.MEDICATION, { m, a -> m.sync().pendingMedications(a).map { it.toRemoteRecord() } }, { m, id, s, k -> m.sync().sentMedication(id, s, k) }, { m, a -> m.sync().countMedications(a) }),
        Entry(RecordType.CHECK_IN, { m, a -> m.sync().pendingCheckIns(a).map { it.toRemoteRecord() } }, { m, id, s, k -> m.sync().sentCheckIn(id, s, k) }, { m, a -> m.sync().countCheckIns(a) }),
        Entry(RecordType.CHECK_IN_SYMPTOM, { m, a -> m.sync().pendingCheckInSymptoms(a).map { it.toRemoteRecord() } }, { m, id, s, k -> m.sync().sentCheckInSymptom(id, s, k) }, { m, a -> m.sync().countCheckInSymptoms(a) }),
        Entry(RecordType.CYCLE_ENTRY, { m, a -> m.sync().pendingCycleEntries(a).map { it.toRemoteRecord() } }, { m, id, s, k -> m.sync().sentCycleEntry(id, s, k) }, { m, a -> m.sync().countCycleEntries(a) }),
        Entry(RecordType.MEDICATION_LOG, { m, a -> m.sync().pendingMedicationLogs(a).map { it.toRemoteRecord() } }, { m, id, s, k -> m.sync().sentMedicationLog(id, s, k) }, { m, a -> m.sync().countMedicationLogs(a) }),
        Entry(RecordType.ACTIVITY_LOG, { m, a -> m.sync().pendingActivityLogs(a).map { it.toRemoteRecord() } }, { m, id, s, k -> m.sync().sentActivityLog(id, s, k) }, { m, a -> m.sync().countActivityLogs(a) }),
    )

    /**
     * A health row goes up only once it's on its key's id (measure, day, platform): one restored from
     * an older backup keeps its random id and no day until the launch step keys it, and uploading it
     * first would leave a copy on the server under an id nothing deletes.
     */
    val health: List<Health> = listOf(
        Health(RecordType.HEALTH_SAMPLE, { h, a ->
            h.sync().pendingSamples(a).filter { it.id == NaturalKeys.healthSampleId(it.typeID, it.dayKey) }.map { it.toHealthRecord() }
        }, { h, id, s -> h.sync().sentSample(id, s) }),
        Health(RecordType.HEALTH_ACTIVITY_SAMPLE, { h, a ->
            h.sync().pendingActivity(a).filter { it.id == NaturalKeys.healthActivitySampleId(it.activityID, it.dayKey) }.map { it.toHealthRecord() }
        }, { h, id, s -> h.sync().sentActivity(id, s) }),
        Health(RecordType.HEALTH_FLOW_SAMPLE, { h, a ->
            h.sync().pendingFlow(a).filter { it.id == NaturalKeys.healthFlowSampleId(it.dayKey) }.map { it.toHealthRecord() }
        }, { h, id, s -> h.sync().sentFlow(id, s) }),
    )
}
