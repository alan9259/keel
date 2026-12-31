package com.therecalibrationyears.keel

import android.app.Application
import androidx.work.Configuration
import androidx.work.ListenableWorker
import androidx.work.NetworkType
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.SynchronousExecutor
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.testing.WorkManagerTestInitHelper
import com.therecalibrationyears.keel.data.sync.SyncReport
import com.therecalibrationyears.keel.sync.SyncMode
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The background sync jobs (plan P3b): one request at a time once there's a connection, an hourly
 * job while she's signed in and none after, and what a pass's result asks WorkManager to do next.
 * WorkManager's own test helpers run them. The pass itself is `SyncScenarioTests` (core/data) and
 * `KeelAppControllerTests`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class SyncWorkerTests {
    private val context get() = RuntimeEnvironment.getApplication()
    private val work get() = WorkManager.getInstance(context)

    @Before fun setUp() {
        WorkManagerTestInitHelper.initializeTestWorkManager(context, Configuration.Builder().setExecutor(SynchronousExecutor()).build())
    }

    @Test fun aRequestWaitsForAConnectionAndManyRequestsAreOne() {
        val schedule = WorkManagerSyncSchedule(context)
        repeat(3) { schedule.request() }
        val requests = work.getWorkInfosForUniqueWork(SyncWorker.NOW).get()
        assertEquals(1, requests.size)
        assertEquals(WorkInfo.State.ENQUEUED, requests.single().state)
        assertEquals(NetworkType.CONNECTED, requests.single().constraints.requiredNetworkType)

        // Once connected it runs; with no app container (her databases not open) it does nothing and succeeds.
        WorkManagerTestInitHelper.getTestDriver(context)!!.setAllConstraintsMet(requests.single().id)
        assertEquals(WorkInfo.State.SUCCEEDED, work.getWorkInfoById(requests.single().id).get()!!.state)
    }

    @Test fun theHourlyJobRunsOnlyWhileSheIsSignedIn() {
        val schedule = WorkManagerSyncSchedule(context)
        schedule.setPeriodic(true)
        schedule.setPeriodic(true)
        val periodic = work.getWorkInfosForUniqueWork(SyncWorker.PERIODIC).get()
        assertEquals(1, periodic.size)
        assertEquals(TimeUnit.HOURS.toMillis(1), periodic.single().periodicityInfo?.repeatIntervalMillis)
        assertEquals(NetworkType.CONNECTED, periodic.single().constraints.requiredNetworkType)

        schedule.request()
        schedule.setPeriodic(false)
        assertTrue(work.getWorkInfosForUniqueWork(SyncWorker.PERIODIC).get().all { it.state == WorkInfo.State.CANCELLED })
        assertTrue(work.getWorkInfosForUniqueWork(SyncWorker.NOW).get().all { it.state == WorkInfo.State.CANCELLED })
    }

    private fun report(failure: String? = null, mode: SyncMode = SyncMode.SYNCING) = SyncReport(failure = failure, mode = mode)

    @Test fun aFailedPassOrChangesStillWaitingAreTriedAgainUpToALimit() {
        assertEquals(ListenableWorker.Result.success(), SyncWorker.outcome(report(), unsent = 0, attempt = 0))
        assertEquals(ListenableWorker.Result.retry(), SyncWorker.outcome(report(failure = "offline"), unsent = 0, attempt = 0))
        assertEquals(ListenableWorker.Result.retry(), SyncWorker.outcome(report(), unsent = 3, attempt = 2))
        assertEquals("another pass was running", ListenableWorker.Result.retry(), SyncWorker.outcome(null, unsent = 3, attempt = 0))
        assertEquals("local-only: nothing waits", ListenableWorker.Result.success(), SyncWorker.outcome(null, unsent = 0, attempt = 0))
        assertEquals("it gives up; the hourly job and her next change start again",
            ListenableWorker.Result.success(), SyncWorker.outcome(report(failure = "offline"), unsent = 3, attempt = SyncWorker.ATTEMPTS - 1))
    }

    /** The kill switch sheds load: a paused pass isn't tried again, though her changes wait (P3b review). */
    @Test fun aPausedPassIsNotTriedAgain() {
        assertEquals(ListenableWorker.Result.success(), SyncWorker.outcome(report(mode = SyncMode.PAUSED), unsent = 5, attempt = 0))
        // Paused, but it couldn't even ask the server (no signal): that's tried again (second P3b review).
        assertEquals(ListenableWorker.Result.retry(), SyncWorker.outcome(report(failure = "offline", mode = SyncMode.PAUSED), unsent = 5, attempt = 0))
    }

    private class Passes(val result: SyncReport?, val unsent: Int) : SyncPasses {
        var runs = 0
        override suspend fun syncNow(): SyncReport? = result.also { runs += 1 }
        override suspend fun unsentCount(): Int = unsent
    }

    @Test fun theWorkerRunsAPassAndActsOnItsResult() = runBlocking {
        val before = SyncWorker.passes
        try {
            val failing = Passes(report(failure = "offline"), unsent = 2)
            SyncWorker.passes = { failing }
            assertEquals(ListenableWorker.Result.retry(), TestListenableWorkerBuilder<SyncWorker>(context).build().doWork())
            assertEquals(1, failing.runs)
            val done = Passes(report(), unsent = 0)
            SyncWorker.passes = { done }
            assertEquals(ListenableWorker.Result.success(), TestListenableWorkerBuilder<SyncWorker>(context).build().doWork())
        } finally {
            SyncWorker.passes = before
        }
    }

    /** No container (her databases won't open, or this isn't Keel's application): nothing to run. */
    @Test fun theWorkerDoesNothingWithoutTheAppsContainer() = runBlocking {
        val before = SyncWorker.passes
        try {
            SyncWorker.passes = { null }
            assertEquals(ListenableWorker.Result.success(), TestListenableWorkerBuilder<SyncWorker>(context).build().doWork())
        } finally {
            SyncWorker.passes = before
        }
    }
}
