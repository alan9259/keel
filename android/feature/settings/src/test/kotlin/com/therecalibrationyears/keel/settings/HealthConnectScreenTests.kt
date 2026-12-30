package com.therecalibrationyears.keel.settings

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performScrollTo
import com.therecalibrationyears.keel.designsystem.KeelThemeProvider
import com.therecalibrationyears.keel.domain.HealthAvailability
import com.therecalibrationyears.keel.domain.HealthImportReport
import com.therecalibrationyears.keel.domain.HealthImportReport.Outcome
import com.therecalibrationyears.keel.domain.HealthSnapshot
import java.time.Instant
import java.time.LocalDate
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

private class FakeHealthConnect(connected: Boolean, report: HealthImportReport?) : HealthConnectActions {
    override val connected: Flow<Boolean> = MutableStateFlow(connected)
    override val hasImportedData: Flow<Boolean> = MutableStateFlow(true)
    override val disabledItems: Flow<Set<String>> = MutableStateFlow(emptySet())
    override val lastImport: Flow<HealthImportReport?> = MutableStateFlow(report)
    var syncs = 0
    override suspend fun availability() = HealthAvailability.AVAILABLE
    override suspend fun connect() = true
    override fun syncNow() { syncs++ }
    override suspend fun disconnect() = Unit
    override suspend fun setSyncing(itemId: String, on: Boolean) = Unit
    override suspend fun removeImported() = 0
    override fun manageAccess() = Unit
}

/**
 * Android-only: the Health Connect screen's "Last import" section (30 Dec 2026), one line per
 * item, so a screen with no data says why and a tester's screenshot shows what Keel read.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = "w412dp-h915dp-xxhdpi")
class HealthConnectScreenTests {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    private val day = LocalDate.of(2026, 12, 29)
    private val report = HealthImportReport.of(
        HealthSnapshot(
            sleepByDay = mapOf(day to 6.9),
            activityAmounts = mapOf("steps" to mapOf(day.minusDays(1) to 4000.0, day to 5500.0)),
            readFailures = mapOf("heartVitals" to "SecurityException"),
            notAllowed = setOf("bodyWeight"),
        ),
        disabled = setOf("periods"),
        at = Instant.parse("2026-12-30T10:14:00Z"),
    )

    private fun show(actions: FakeHealthConnect) = compose.setContent { KeelThemeProvider { HealthConnectScreen(actions, onBack = {}) } }

    @Test fun connectedShowsEachItemsLastImport() {
        show(FakeHealthConnect(connected = true, report = report))
        compose.onNodeWithText("Last import").performScrollTo().assertIsDisplayed()
        compose.onNodeWithContentDescription("Steps: 2 days").performScrollTo().assertIsDisplayed()
        compose.onNodeWithContentDescription("Sleep: 1 night").assertExists()
        compose.onNodeWithContentDescription("Heart & vitals: Couldn't read (SecurityException)").assertExists()
        compose.onNodeWithContentDescription("Body weight: Not allowed in Health Connect").assertExists()
        compose.onNodeWithContentDescription("Periods: Switched off").assertExists()
        compose.onNodeWithContentDescription("Distance: Nothing found").assertExists()
        compose.onAllNodesWithText("Keel couldn't save what it read. It will try again next time.").assertCountEquals(0)
    }

    @Test fun aFailedSaveIsSaid() {
        show(FakeHealthConnect(connected = true, report = report.copy(saveFailed = true)))
        compose.onNodeWithText("Keel couldn't save what it read. It will try again next time.").performScrollTo().assertIsDisplayed()
    }

    @Test fun nothingBeforeAnImportOrWhenNotConnected() {
        show(FakeHealthConnect(connected = true, report = null))
        compose.onAllNodesWithText("Last import").assertCountEquals(0)
    }

    @Test fun notConnectedShowsNoReport() {
        show(FakeHealthConnect(connected = false, report = report))
        compose.onAllNodesWithText("Last import").assertCountEquals(0)
    }

    @Test fun wordsForEachOutcome() {
        assertEquals("Nothing found", HealthImportWords.outcome("steps", Outcome.Read(0)))
        assertEquals("1 day", HealthImportWords.outcome("steps", Outcome.Read(1)))
        assertEquals("12 days", HealthImportWords.outcome("steps", Outcome.Read(12)))
        assertEquals("1 night", HealthImportWords.outcome("sleep", Outcome.Read(1)))
        assertEquals("4 nights", HealthImportWords.outcome("sleep", Outcome.Read(4)))
        assertEquals("Nothing found", HealthImportWords.outcome("sleep", Outcome.Read(0)))
        assertEquals("Not allowed in Health Connect", HealthImportWords.outcome("periods", Outcome.NotAllowed))
        assertEquals("Switched off", HealthImportWords.outcome("periods", Outcome.SwitchedOff))
        assertEquals("Couldn't read (RemoteException)", HealthImportWords.outcome("steps", Outcome.Failed("RemoteException")))
    }
}
