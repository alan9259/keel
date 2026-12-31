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

    @Test fun aFailedPassOrChangesStillWaitingAreTriedAgainUpToALimit() {
        assertEquals(ListenableWorker.Result.success(), SyncWorker.outcome(failure = null, unsent = 0, attempt = 0))
        assertEquals(ListenableWorker.Result.retry(), SyncWorker.outcome(failure = "offline", unsent = 0, attempt = 0))
        assertEquals(ListenableWorker.Result.retry(), SyncWorker.outcome(failure = null, unsent = 3, attempt = 2))
        assertEquals("it gives up; the hourly job and her next change start again",
            ListenableWorker.Result.success(), SyncWorker.outcome(failure = "offline", unsent = 3, attempt = SyncWorker.ATTEMPTS - 1))
    }

    @Test fun theWorkerDoesNothingWithoutHerDatabases() = runBlocking {
        val worker = TestListenableWorkerBuilder<SyncWorker>(context).build()
        assertEquals(ListenableWorker.Result.success(), worker.doWork())
    }
}
