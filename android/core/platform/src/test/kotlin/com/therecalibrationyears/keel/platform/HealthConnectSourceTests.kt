package com.therecalibrationyears.keel.platform

import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.records.Record
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.response.ReadRecordsResponse
import com.therecalibrationyears.keel.domain.HealthSyncCatalog
import com.therecalibrationyears.keel.domain.KeelClock
import java.lang.reflect.Proxy
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlin.reflect.KClass
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Android-only: an empty period read lets Keel remove imported period days she deleted in Health
 * Connect, so a read that *failed* (Health Connect refusing a read from the background, its rate
 * limit, a dropped connection) must not look like an empty one. And a failed read stops only its
 * own item, which the import report then names.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34]) // for android.util.Log in the failure path
class HealthConnectSourceTests {
    private val clock = object : KeelClock {
        override fun now(): Instant = Instant.parse("2026-10-21T01:00:00Z")
        override fun zone(): ZoneId = ZoneId.of("Australia/Sydney")
    }
    private val window = LocalDate.of(2026, 9, 21)

    /**
     * A Health Connect client that allows [granted] and returns no records, except that every
     * read fails when [readFails], and a read of [failing] throws [failure].
     */
    private fun client(
        readFails: Boolean,
        granted: Set<String> = setOf(HealthConnectReads.MENSTRUATION),
        failing: KClass<out Record>? = null,
        failure: Exception = IllegalArgumentException("Invalid time range"), // not-copy: exception message
    ): HealthConnectClient {
        val permissions = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(PermissionController::class.java)) { _, method, _ ->
            when (method.name) {
                "getGrantedPermissions" -> granted
                else -> error("unexpected ${method.name}")
            }
        } as PermissionController
        return Proxy.newProxyInstance(javaClass.classLoader, arrayOf(HealthConnectClient::class.java)) { _, method, args ->
            when (method.name) {
                "getPermissionController" -> permissions
                "readRecords" -> {
                    if (readFails) throw SecurityException("Caller doesn't have permission to read data in background")
                    val request = args!![0] as ReadRecordsRequest<*>
                    if (request.recordType == failing) throw failure
                    // The response's constructor is internal to the library.
                    ReadRecordsResponse::class.java.declaredConstructors.single().apply { isAccessible = true }
                        .newInstance(emptyList<Record>(), null)
                }
                else -> error("unexpected ${method.name}")
            }
        } as HealthConnectClient
    }

    private fun source(
        readFails: Boolean = false,
        granted: Set<String> = setOf(HealthConnectReads.MENSTRUATION),
        failing: KClass<out Record>? = null,
    ) = HealthConnectSource(clock, sdkStatus = { HealthConnectClient.SDK_AVAILABLE }, clientFactory = { client(readFails, granted, failing) })

    @Test fun aFailedPeriodReadReconcilesNothing() = runBlocking {
        val snapshot = source(readFails = true).snapshot(365, window)
        assertTrue(snapshot.menstrualFlow.isEmpty())
        assertNull("a failed read must not remove her imported period days", snapshot.flowWindowStart)
    }

    @Test fun anEmptyPeriodReadReconcilesTheWindow() = runBlocking {
        val snapshot = source(readFails = false).snapshot(365, window)
        assertTrue(snapshot.menstrualFlow.isEmpty())
        assertEquals(window, snapshot.flowWindowStart)
    }

    /**
     * Regression (Samsung tester on Android 17, 30 Dec 2026): a read that failed in a way Keel
     * didn't catch stopped the whole import, so nothing at all was kept. Now the failure is noted
     * against its own item, and everything else still comes in.
     */
    @Test fun aFailedReadStopsOnlyItsOwnItem() = runBlocking {
        val snapshot = source(granted = setOf(HealthConnectReads.SLEEP, HealthConnectReads.MENSTRUATION), failing = SleepSessionRecord::class)
            .snapshot(365, window)
        assertEquals(mapOf("sleep" to "IllegalArgumentException"), snapshot.readFailures)
        assertEquals("periods were still read", window, snapshot.flowWindowStart)
    }

    @Test fun aRefusedPeriodReadIsNamedToo() = runBlocking {
        val snapshot = source(readFails = true).snapshot(365, window)
        assertEquals(mapOf("periods" to "SecurityException"), snapshot.readFailures)
    }

    @Test fun itemsSheHasNotAllowedAreNamed() = runBlocking {
        val snapshot = source().snapshot(365, window)
        assertEquals(HealthSyncCatalog.all.map { it.id }.toSet() - "periods", snapshot.notAllowed)
        assertTrue(snapshot.readFailures.isEmpty())
    }

    /** Every item on Keel's list has the Health Connect permissions it reads, and every read belongs to an item. */
    @Test fun everyItemHasItsPermissions() {
        assertEquals(HealthSyncCatalog.all.map { it.id }, HealthConnectReads.itemPermissions.keys.toList())
        assertEquals((HealthConnectReads.all - HealthConnectReads.HISTORY).toSet(), HealthConnectReads.itemPermissions.values.flatten().toSet())
    }
}
