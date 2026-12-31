package com.therecalibrationyears.keel

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.therecalibrationyears.keel.data.sync.SyncReport
import com.therecalibrationyears.keel.sync.SyncMode
import java.util.concurrent.TimeUnit

/**
 * Where sync passes run (plan §10, P3b): soon after a change or when she opens Keel, and every so
 * often while she's signed in, so her other phones' changes arrive. WorkManager in the app; tests run
 * passes directly. Nothing is ever scheduled in local-only mode (S17).
 */
interface SyncSchedule {
    /** One pass soon, once there's a connection. */
    fun request()

    /** A pass every so often while she's signed in, or none once she isn't. */
    fun setPeriodic(on: Boolean)

    object None : SyncSchedule {
        override fun request() = Unit
        override fun setPeriodic(on: Boolean) = Unit
    }
}

/** [SyncSchedule] on WorkManager: one unique request at a time, and one unique periodic job. */
class WorkManagerSyncSchedule(private val context: Context) : SyncSchedule {
    private val online = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

    override fun request() {
        // A request while one waits changes nothing: the waiting pass sends everything pending.
        WorkManager.getInstance(context).enqueueUniqueWork(
            SyncWorker.NOW, ExistingWorkPolicy.KEEP,
            OneTimeWorkRequestBuilder<SyncWorker>().setConstraints(online)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS).build(),
        )
    }

    override fun setPeriodic(on: Boolean) {
        val work = WorkManager.getInstance(context)
        if (!on) {
            work.cancelUniqueWork(SyncWorker.PERIODIC)
            work.cancelUniqueWork(SyncWorker.NOW)
            return
        }
        work.enqueueUniquePeriodicWork(
            SyncWorker.PERIODIC, ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<SyncWorker>(1, TimeUnit.HOURS).setConstraints(online).build(),
        )
    }
}

/**
 * One sync pass in the background (plan §10, P3b). Does nothing while her databases won't open, in
 * local-only mode, or in a build with no backend. A pass that failed (no signal, the server down),
 * or that left changes she made meanwhile, is tried again later; whatever wasn't sent stays queued.
 */
class SyncWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val passes = passes(applicationContext) ?: return Result.success()
        val report = passes.syncNow()
        return outcome(report, passes.unsentCount(), runAttemptCount)
    }

    companion object {
        const val NOW = "keel.sync" // not-copy: work name
        const val PERIODIC = "keel.sync.periodic" // not-copy: work name
        /** Tries before a request gives up; the hourly job and her next change start again. */
        const val ATTEMPTS = 8

        /** The app's passes: its controller, or none while her databases won't open. Tests set their own. */
        @Volatile var passes: (Context) -> SyncPasses? = { (it.applicationContext as? KeelApplication)?.containerOrNull?.controller }

        /**
         * What a pass's result asks of WorkManager: again later if it failed, didn't run because
         * another was running, or left changes still waiting, up to [ATTEMPTS]. Done otherwise: when
         * nothing is waiting (local-only, no backend), and when the server paused sync (the kill
         * switch is there to shed load; the hourly job asks again).
         */
        fun outcome(report: SyncReport?, unsent: Int, attempt: Int): Result = when {
            report?.mode == SyncMode.PAUSED && report.failure == null -> Result.success()
            (report?.failure != null || unsent > 0) && attempt + 1 < ATTEMPTS -> Result.retry()
            else -> Result.success()
        }
    }
}

/** What the background job needs from the app: one pass, and how much is still to go up. */
interface SyncPasses {
    suspend fun syncNow(): SyncReport?
    suspend fun unsentCount(): Int
}
