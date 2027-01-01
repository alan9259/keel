package com.therecalibrationyears.keel

import android.util.Log
import com.therecalibrationyears.keel.settings.RestoreOutcome
import com.therecalibrationyears.keel.supabase.SupabaseAccountProvider
import com.therecalibrationyears.keel.supabase.SupabaseBackend
import com.therecalibrationyears.keel.supabase.SupabaseSyncProvider
import com.therecalibrationyears.keel.sync.AccountProvider
import com.therecalibrationyears.keel.sync.FakeSyncProvider
import com.therecalibrationyears.keel.sync.FakeSyncServer
import com.therecalibrationyears.keel.sync.SyncProvider
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Sync backends for debug builds (plans P3b, P3c; iOS `DebugSync` and `DevBackend`): Back up and
 * sync signs in to the Supabase dev project, and the debug probe (`uitSyncProbe`) to the fake, by
 * its own account id. Never in a release build (src/release has a stand-in that builds nothing).
 */
object DebugSync {
    /** The account the fake signs in as. */
    const val ACCOUNT = "00000000-0000-4000-8000-00000000fa4e"
    /** One fake server per process. */
    val server = FakeSyncServer()

    /** The dev project (plan D13): its address and publishable key, which is made to ship in apps. */
    private const val DEV_URL = "https://fvhivsajpszuoxhatquy.supabase.co"
    private const val DEV_KEY = "sb_publishable_F-zvynoPCzCAAf2yHzu4lQ_dCq-3DsU"

    /**
     * Built when first needed, never in local-only mode (S17). Her session is kept in the SDK's
     * settings file, private to Keel: fine for the dev project on an emulator; internal and release
     * builds need it kept with the Keystore (P5).
     */
    private val dev by lazy { SupabaseBackend(DEV_URL, DEV_KEY) }

    fun providerFactory(): ((String) -> SyncProvider)? = { account ->
        if (account == ACCOUNT) FakeSyncProvider(server, account) else SupabaseSyncProvider(dev, account)
    }

    fun accountFactory(): (() -> AccountProvider)? = { SupabaseAccountProvider(dev) }

    /**
     * `--es uitRestore <path>` (P4's script; iOS `-uitRestore`): a backup restored as the restore screen
     * does, the path relative to Keel's files folder unless absolute.
     */
    suspend fun restore(container: AppContainer, path: String) {
        fun say(line: String) { Log.i("KEEL_RESTORE", line) } // not-copy: log
        val actions = container.controller.backupActions
        val file = File(path).let { if (it.isAbsolute) it else File(container.appContext.filesDir, path) }
        val bytes = withContext(Dispatchers.IO) { runCatching { file.readBytes() } }.getOrElse { return say("restore failed: $it") }
        actions.read(bytes) ?: return say("restore failed: not a Keel backup")
        when (val outcome = actions.restorePending()) {
            is RestoreOutcome.Done -> say("restored checkIns=${outcome.summary.checkIns} medications=${outcome.summary.medications}")
            else -> say("restore failed: $outcome")
        }
    }

    /** `--ez uitSyncNow true` (P4's script; iOS `-uitSyncNow`): one pass on a phone already signed in. */
    suspend fun syncNow(container: AppContainer) {
        fun say(line: String) { Log.i("KEEL_SYNCNOW", line) } // not-copy: log
        // The app's own launch pass may be running: wait for it, then run this one.
        var ran = container.sync.syncNow()
        repeat(60) { if (ran == null && container.sync.isSyncing) { kotlinx.coroutines.delay(500); ran = container.sync.syncNow() } }
        val report = ran ?: return say("no pass ran mode=${container.sync.mode().raw}")
        say("mode=${report.mode.raw} verified=${report.verified} pushed=${report.pushed} pulled=${report.pulled} failure=${report.failure ?: "none"}")
    }

    /**
     * `--es uitExportTo <path>` (P4's script; iOS `-uitExportTo`): this phone's backup, written to the
     * path, relative to Keel's files folder unless absolute (read it with `run-as … cat files/…`).
     */
    suspend fun export(container: AppContainer, path: String) {
        fun say(line: String) { Log.i("KEEL_EXPORT", line) } // not-copy: log
        try {
            val bytes = container.controller.backupActions.exportData()
            val file = File(path).let { if (it.isAbsolute) it else File(container.appContext.filesDir, path) }
            withContext(Dispatchers.IO) { file.writeBytes(bytes) }
            say("wrote bytes=${bytes.size} path=${file.absolutePath}")
        } catch (e: Exception) {
            say("export failed: $e")
        }
    }

    /**
     * `--es uitSignInEmail <email> --es uitSignInPassword <password>` (iOS `-uitSignIn`): signs in to
     * a dev test account as Back up and sync does, runs one pass and logs it as KEEL_SIGNIN.
     */
    suspend fun signIn(container: AppContainer, email: String, password: String) {
        fun say(line: String) { Log.i("KEEL_SIGNIN", line) } // not-copy: log
        val sync = container.sync
        val account = accountFactory()?.invoke() ?: return say("no backend in this build")
        if (sync.mode() == com.therecalibrationyears.keel.sync.SyncMode.LOCAL_ONLY) sync.chooseToSync()
        try {
            sync.signedIn(account.signIn(email, password))
            val report = sync.syncNow() ?: return say("signed in; no pass ran")
            say("signed in mode=${report.mode.raw} verified=${report.verified} pushed=${report.pushed} pulled=${report.pulled} failure=${report.failure ?: "none"}")
        } catch (e: Exception) {
            sync.cancelConnecting()
            say("sign-in failed: $e")
        }
    }

    private fun say(line: String) { Log.i("KEEL_SYNCPROBE", line) } // not-copy: log

    /**
     * `--ez uitSyncProbe true [--es uitSyncProbeRestore <path>]` (plan P3b, gate): S1 on this
     * emulator's real databases. Optionally restores a backup first (as a local-only restore does),
     * marks every row synced as iPhones up to 1.1.0 did (R14), signs in to the fake, runs one pass,
     * and logs each table's counts on the phone and the server. Then stops syncing, which keeps the
     * phone's data.
     */
    suspend fun probe(container: AppContainer, restorePath: String?) {
        val controller = container.controller
        val sync = container.sync
        if (restorePath != null) {
            val bytes = withContext(Dispatchers.IO) { File(restorePath).readBytes() }
            val preview = controller.backupActions.read(bytes) ?: return say("restore failed: not a Keel backup")
            when (val outcome = controller.backupActions.restorePending()) {
                is RestoreOutcome.Done -> say("restored checkIns=${outcome.summary.checkIns} medications=${outcome.summary.medications} (file had ${preview.checkIns})")
                else -> return say("restore failed: $outcome")
            }
        }
        val rows = withContext(Dispatchers.IO) {
            val db = container.database.openHelper.writableDatabase
            listOf("user_profile", "check_in", "symptom", "symptom_choice", "check_in_symptom", "cycle_entry", "medication", "medication_log", "activity_log")
                .sumOf { table -> db.compileStatement("UPDATE $table SET syncStatusRaw = 'synced'").executeUpdateDelete() } // not-copy: SQL
        }
        say("before mode=${sync.mode().raw} rows=$rows allMarkedSynced=true providersBuilt=${sync.providersBuilt}")

        sync.chooseToSync()
        sync.signedIn(ACCOUNT)
        val report = sync.syncNow() ?: return say("no pass ran")
        say(
            "pass mode=${report.mode.raw} verified=${report.verified} pushed=${report.pushed} pulled=${report.pulled} " +
                "applied=${report.applied} unlinked=${report.unlinked} failure=${report.failure ?: "none"}",
        )
        val serverCounts = server.counts(ACCOUNT).associateBy { it.table }
        var allMatch = true
        for ((table, phone) in sync.counts(ACCOUNT)) {
            val there = serverCounts[table]
            val match = phone.live == there?.live && phone.tombstones == there.tombstones
            allMatch = allMatch && match
            say("table $table phone=${phone.live}+${phone.tombstones} server=${there?.live ?: -1}+${there?.tombstones ?: -1} match=$match")
        }
        say("counts allMatch=$allMatch providersBuilt=${sync.providersBuilt} unsent=${sync.unsentCount()}")
        try {
            sync.stopSyncing()
            val left = server.counts(ACCOUNT).sumOf { it.live + it.tombstones }
            say("stopped mode=${sync.mode().raw} serverRows=$left phoneCheckIns=${withContext(Dispatchers.IO) { container.database.checkIns().live().size }}")
        } catch (e: Exception) {
            say("stop failed: $e")
        }
    }
}
