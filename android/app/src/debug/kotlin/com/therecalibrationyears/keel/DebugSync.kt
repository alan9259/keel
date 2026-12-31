package com.therecalibrationyears.keel

import android.util.Log
import com.therecalibrationyears.keel.settings.RestoreOutcome
import com.therecalibrationyears.keel.sync.FakeSyncProvider
import com.therecalibrationyears.keel.sync.FakeSyncServer
import com.therecalibrationyears.keel.sync.SyncProvider
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The fake sync backend for debug builds (plan P3b; iOS `DebugSync`): the debug probe
 * (`uitSyncProbe`) signs in to it. Nothing else does: there's no sign-in screen until P3c, so a
 * debug build stays local-only like a release build. Never in a release build (src/release has a
 * stand-in that builds nothing).
 */
object DebugSync {
    /** The account the fake signs in as. */
    const val ACCOUNT = "00000000-0000-4000-8000-00000000fa4e"
    /** One fake server per process. */
    val server = FakeSyncServer()

    fun providerFactory(): ((String) -> SyncProvider)? = { account -> FakeSyncProvider(server, account) }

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
