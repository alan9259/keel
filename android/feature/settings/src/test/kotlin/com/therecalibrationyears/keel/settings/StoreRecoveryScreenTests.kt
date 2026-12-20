package com.therecalibrationyears.keel.settings

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import com.therecalibrationyears.keel.designsystem.KeelThemeProvider
import com.therecalibrationyears.keel.domain.StoreOpening.Reason
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** "Keel can't open your entries" (iOS `StoreRecoveryView`), driven as she would. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = "w412dp-h915dp-xxhdpi")
class StoreRecoveryScreenTests {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    private val info = AppInfo("1.0.0", "1.0.0 (5)", "Android 16 (API 36)", "Google Pixel 8")
    private var triedAgain = 0
    private var startedFresh = 0

    /** The dialog's button, not the link of the same name behind it. */
    private fun dialogButton(text: String) = compose.onNode(hasText(text) and hasAnyAncestor(isDialog()))

    private fun show(reason: Reason, retryFailed: Boolean = false, startFreshWorks: Boolean = true) = compose.setContent {
        KeelThemeProvider {
            StoreRecoveryScreen(
                reason, retryFailed, info,
                onTryAgain = { triedAgain++ },
                onStartFresh = { startedFresh++; startFreshWorks },
            )
        }
    }

    @Test fun saysHerEntriesAreSafeAndUnchanged() {
        show(Reason.COULD_NOT_OPEN)
        compose.onNodeWithText("Keel can't open your entries").assertIsDisplayed()
        compose.onNodeWithText("Something is stopping Keel from opening your entries. They're still on this phone and haven't been changed.").assertIsDisplayed()
        compose.onNodeWithText("Try again, and if it keeps happening, email us and we'll help.").assertIsDisplayed()
        assertEquals(0, compose.onAllNodesWithText("Still not opening. Your entries are unchanged.").fetchSemanticsNodes().size)
    }

    @Test fun lowStorageSaysWhy() {
        show(Reason.LOW_STORAGE)
        compose.onNodeWithText("Your phone is almost out of space, and Keel needs a little room to open your entries after an update. They're safe on this phone and haven't been changed.").assertIsDisplayed()
        compose.onNodeWithText("Free up some space on your phone, then try again.").assertIsDisplayed()
    }

    @Test fun tryAgainAsksAndSaysWhenItStillWontOpen() {
        show(Reason.COULD_NOT_OPEN, retryFailed = true)
        compose.onNodeWithText("Still not opening. Your entries are unchanged.").assertIsDisplayed()
        compose.onNodeWithText("Try again").performScrollTo().performClick()
        assertEquals(1, triedAgain)
    }

    /** Start fresh asks first; Cancel changes nothing. */
    @Test fun startFreshAsksFirst() {
        show(Reason.COULD_NOT_OPEN)
        compose.onNodeWithText("Start fresh").performScrollTo().performClick()
        compose.onNodeWithText("Start fresh?").assertIsDisplayed()
        compose.onNodeWithText("Keel will open empty. Your current entries are moved aside on this phone, not deleted, so we can help you get them back.").assertIsDisplayed()
        compose.onNodeWithText("Cancel").performClick()
        assertEquals(0, startedFresh)

        compose.onNodeWithText("Start fresh").performScrollTo().performClick()
        dialogButton("Start fresh").performClick()
        assertEquals(1, startedFresh)
    }

    @Test fun startFreshThatCantMoveTheFilesSaysNothingChanged() {
        show(Reason.COULD_NOT_OPEN, startFreshWorks = false)
        compose.onNodeWithText("Start fresh").performScrollTo().performClick()
        dialogButton("Start fresh").performClick()
        compose.onNodeWithText("Keel couldn't start fresh").assertIsDisplayed()
        compose.onNodeWithText("Nothing was changed. Try again, or email us and we'll help.").assertIsDisplayed()
    }
}
