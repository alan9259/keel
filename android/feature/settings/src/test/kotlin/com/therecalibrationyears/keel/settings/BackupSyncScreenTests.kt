package com.therecalibrationyears.keel.settings

import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.isSelectable
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import com.therecalibrationyears.keel.designsystem.KeelThemeProvider
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

private class FakeBackupSync(mode: BackupSyncMode = BackupSyncMode.LOCAL_ONLY) : BackupSyncActions {
    override val status = MutableStateFlow(BackupSyncStatus(mode, healthUploadOn = false, lastSyncedAt = null))
    override val zone: ZoneId = ZoneOffset.UTC
    var outcome: AccountOutcome = AccountOutcome.SignedIn
    var leaves = LeaveOutcome.DONE
    var unsent = 0
    val calls = mutableListOf<String>()

    private fun to(mode: BackupSyncMode) { status.value = status.value.copy(mode = mode) }
    override suspend fun chooseToSync() { calls += "choose"; to(BackupSyncMode.CONNECTING) }
    override suspend fun cancelConnecting() { calls += "cancel"; to(BackupSyncMode.LOCAL_ONLY) }
    override suspend fun signIn(email: String, password: String): AccountOutcome {
        calls += "signIn $email $password"
        if (outcome == AccountOutcome.SignedIn) to(BackupSyncMode.UPLOADING)
        return outcome
    }
    override suspend fun signInAgain(email: String, password: String): AccountOutcome {
        calls += "again $email $password"
        if (outcome == AccountOutcome.SignedIn) status.value = status.value.copy(needsSignIn = false)
        return outcome
    }
    override suspend fun createAccount(email: String, password: String): AccountOutcome {
        calls += "create $email $password"
        if (outcome == AccountOutcome.SignedIn) to(BackupSyncMode.UPLOADING)
        return outcome
    }
    override fun backUpNow() { calls += "backUp" }
    override suspend fun setHealthUpload(on: Boolean) { calls += "health $on"; status.value = status.value.copy(healthUploadOn = on) }
    override suspend fun unsentCount() = unsent
    override suspend fun stopSyncing(): LeaveOutcome { calls += "stop"; if (leaves == LeaveOutcome.DONE) to(BackupSyncMode.LOCAL_ONLY); return leaves }
    override fun signOut() { calls += "signOut" }
    /** Holds Delete account until completed, with the engine's leaving state on meanwhile. */
    var gate: kotlinx.coroutines.CompletableDeferred<Unit>? = null
    override suspend fun deleteAccount(): LeaveOutcome {
        calls += "delete"
        gate?.let {
            status.value = status.value.copy(leaving = true)
            it.await()
            status.value = status.value.copy(leaving = false)
        }
        return leaves
    }
    var keeps = KeepOutcome.KEPT
    override suspend fun keepAccount(): KeepOutcome {
        calls += "keep"
        when (keeps) {
            KeepOutcome.KEPT -> status.value = status.value.copy(deletionPending = false)
            KeepOutcome.ALREADY_DELETED -> status.value = status.value.copy(mode = BackupSyncMode.LOCAL_ONLY, deletionPending = false)
            KeepOutcome.OFFLINE, KeepOutcome.NOT_SETTLED, KeepOutcome.ALREADY_LEAVING, KeepOutcome.NOTHING_PENDING -> Unit
        }
        return keeps
    }
    override suspend fun stopSyncingHere(): LeaveOutcome { calls += "stopHere"; to(BackupSyncMode.LOCAL_ONLY); return LeaveOutcome.DONE }
}

/** Back up and sync (iOS `BackupSyncView`, plan P3c), driven as she would. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = "w412dp-h915dp-xxhdpi")
class BackupSyncScreenTests {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    private fun show(actions: FakeBackupSync) = compose.setContent { KeelThemeProvider { BackupSyncScreen(actions, onBack = {}) } }

    /** The email field, then the password field. */
    private fun fillIn(email: String, password: String) {
        compose.onAllNodes(hasSetTextAction())[0].performTextInput(email)
        compose.onAllNodes(hasSetTextAction())[1].performTextInput(password)
    }

    private fun dialogButton(text: String) = compose.onNode(hasText(text) and hasClickAction() and hasAnyAncestor(isDialog()))

    @Test fun localOnlyExplainsAndStartsSigningIn() {
        val actions = FakeBackupSync()
        show(actions)
        compose.onNodeWithText("They stay on this phone too, and you can stop at any time.").assertIsDisplayed()
        compose.onNode(hasText("Back up and sync") and hasClickAction()).performClick()
        compose.waitForIdle()
        assertEquals(listOf("choose"), actions.calls)
        compose.onNodeWithText("Create an account").assertIsDisplayed()
    }

    @Test fun signingInNeedsAnAddressAndAPasswordThenSignsIn() {
        val actions = FakeBackupSync(BackupSyncMode.CONNECTING)
        show(actions)
        val signIn = compose.onNode(hasText("Sign in") and hasClickAction() and isSelectable().not())
        signIn.assertIsNotEnabled()
        fillIn("her@example.com", "secret pass")
        signIn.assertIsEnabled().performClick()
        compose.waitForIdle()
        assertEquals("signIn her@example.com secret pass", actions.calls.last())
        compose.onNodeWithText("Backing up your entries").assertIsDisplayed()
    }

    @Test fun thePasswordIsHiddenUntilSheShowsIt() {
        show(FakeBackupSync(BackupSyncMode.CONNECTING))
        fillIn("her@example.com", "secret pass")
        // What's drawn: dots while hidden, the password once she shows it.
        fun drawn(field: Int): String {
            val layouts = mutableListOf<TextLayoutResult>()
            compose.onAllNodes(hasSetTextAction())[field].fetchSemanticsNode().config[SemanticsActions.GetTextLayoutResult].action!!(layouts)
            return layouts.first().layoutInput.text.text
        }
        assertEquals("her@example.com", drawn(0))
        assertEquals("\u2022".repeat(11), drawn(1))
        compose.onNodeWithContentDescription("Show password").performClick()
        assertEquals("secret pass", drawn(1))
        compose.onNodeWithContentDescription("Hide password").performClick()
        assertEquals("\u2022".repeat(11), drawn(1))
    }

    @Test fun noConnectionAndAWrongPasswordSayDifferentThings() {
        val actions = FakeBackupSync(BackupSyncMode.CONNECTING).apply { outcome = AccountOutcome.Offline }
        show(actions)
        fillIn("her@example.com", "secret")
        compose.onNode(hasText("Sign in") and hasClickAction() and isSelectable().not()).performClick()
        compose.onNodeWithText("Keel couldn't reach the server. Check your connection, or try again in a moment.").assertIsDisplayed()
        actions.outcome = AccountOutcome.Refused
        compose.onNode(hasText("Sign in") and hasClickAction() and isSelectable().not()).performClick()
        compose.onNodeWithText("That email and password don't match an account, or the address isn't confirmed yet.").assertIsDisplayed()
        compose.onNodeWithText("Create an account").performClick()
        compose.onNodeWithText("That email and password don't match an account, or the address isn't confirmed yet.").assertDoesNotExist()
        compose.onNode(hasText("Create account") and hasClickAction()).performClick()
        compose.onNodeWithText("Keel couldn't make your account just now. Try again in a moment.").assertIsDisplayed()
    }

    @Test fun anAccountThatNeedsConfirmingSaysWhereTheLinkWent() {
        val actions = FakeBackupSync(BackupSyncMode.CONNECTING).apply { outcome = AccountOutcome.ConfirmEmail }
        show(actions)
        compose.onNodeWithText("Create an account").performClick()
        fillIn("her@example.com", "secret")
        compose.onNode(hasText("Create account") and hasClickAction()).performClick()
        compose.onNodeWithText("Check your email").assertIsDisplayed()
        compose.onNodeWithText("We've sent a link to her@example.com. Open it to confirm your address, then come back and sign in.").assertIsDisplayed()
        compose.onNode(hasText("Sign in") and hasClickAction()).performClick()
        compose.onNodeWithText("Check your email").assertDoesNotExist()
        compose.onNodeWithText("Not now").performClick()
        compose.waitForIdle()
        assertEquals("cancel", actions.calls.last())
        compose.onNodeWithText("They stay on this phone too, and you can stop at any time.").assertIsDisplayed()
    }

    @Test fun signedInShowsTheBackupAndTheHealthSwitch() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING)
        actions.status.value = actions.status.value.copy(lastSyncedAt = Instant.parse("2027-01-01T09:15:00Z"))
        show(actions)
        compose.onNodeWithText("Backed up").assertIsDisplayed()
        compose.onNode(hasText("Last backed up", substring = true)).assertIsDisplayed()
        compose.onNodeWithText("Back up now").performClick()
        compose.onNodeWithText("Back up Health Connect data").performClick()
        compose.waitForIdle()
        assertEquals(listOf("backUp", "health true", "backUp"), actions.calls)
        compose.onNode(hasText("Back up Health Connect data") and isToggleable()).assertIsOn()
        actions.status.value = actions.status.value.copy(mode = BackupSyncMode.PAUSED)
        compose.onNodeWithText("Backup is paused").assertIsDisplayed()
    }

    @Test fun signingOutWithChangesNotBackedUpWarnsHer() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING).apply { unsent = 2 }
        show(actions)
        compose.onNodeWithText("Sign out").performScrollTo().performClick()
        compose.onNodeWithText("Some changes haven't backed up yet. If you sign out now, they'll be lost.").assertIsDisplayed()
        dialogButton("Cancel").performClick()
        assertEquals(emptyList<String>(), actions.calls)
        actions.unsent = 0
        compose.onNodeWithText("Sign out").performScrollTo().performClick()
        compose.onNodeWithText("Your entries leave this phone. They're safe in your account, and come back when you sign in again.").assertIsDisplayed()
        dialogButton("Sign out").performClick()
        compose.waitForIdle()
        assertEquals(listOf("signOut"), actions.calls)
    }

    /** Each outcome says what happened, and no more: a lost reply isn't "nothing was deleted". */
    @Test fun stoppingSyncSaysWhatHappened() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING).apply { leaves = LeaveOutcome.OFFLINE }
        show(actions)
        compose.onNodeWithText("Stop syncing").performScrollTo().performClick()
        compose.onNodeWithText("This deletes your Keel account and the copy in it. Everything stays on this phone.").assertIsDisplayed()
        dialogButton("Stop syncing").performClick()
        compose.waitForIdle()
        assertEquals(listOf("stop"), actions.calls)
        compose.onNodeWithText("Keel couldn't reach the server, so it doesn't know yet whether your account was deleted. Try again when you're connected.")
            .performScrollTo().assertIsDisplayed()
        actions.leaves = LeaveOutcome.REFUSED
        compose.onNodeWithText("Stop syncing").performScrollTo().performClick()
        dialogButton("Stop syncing").performClick()
        compose.onNodeWithText("Nothing was deleted. Try again in a moment.").performScrollTo().assertIsDisplayed()
        actions.leaves = LeaveOutcome.SIGNED_OUT
        compose.onNodeWithText("Delete account").performScrollTo().performClick()
        dialogButton("Delete account").performClick()
        compose.onNodeWithText("Keel can't reach your account. Sign in again to delete it, or stop syncing to keep everything on this phone.")
            .performScrollTo().assertIsDisplayed()
        actions.calls.clear()
        actions.leaves = LeaveOutcome.DONE
        compose.onNodeWithText("Delete account").performScrollTo().performClick()
        compose.onNodeWithText("Delete your account?").assertIsDisplayed()
        dialogButton("Delete account").performClick()
        compose.waitForIdle()
        assertEquals(listOf("delete"), actions.calls)
    }

    /** A deletion waiting to be settled: the screen says so, and signing out says what it risks. */
    @Test fun aPendingDeletionIsShownAndSigningOutWarnsOfIt() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING)
        actions.status.value = actions.status.value.copy(deletionPending = true)
        show(actions)
        compose.onNodeWithText("Deleting your account").assertIsDisplayed()
        compose.onNodeWithText("Keel hasn't heard yet whether your account was deleted. Try again below, or keep your account.").assertIsDisplayed()
        compose.onNodeWithText("Back up now").assertDoesNotExist()
        compose.onNodeWithText("Sign out").performScrollTo().performClick()
        compose.onNodeWithText("Your account may already be deleted. If you sign out now, the entries on this phone are deleted too, and there may be no other copy.")
            .assertIsDisplayed()
        dialogButton("Sign out anyway").assertExists()
    }

    /** Her session lost: she signs in again right here, and another account is turned away. */
    @Test fun aLostSessionAsksHerToSignInAgain() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING)
        actions.status.value = actions.status.value.copy(needsSignIn = true)
        show(actions)
        compose.onNodeWithText("Sign in again").assertIsDisplayed()
        compose.onNodeWithText("Keel can't reach your account until you sign in again. Your entries are safe on this phone.").assertIsDisplayed()
        fillIn("her@example.com", "secret")
        actions.outcome = AccountOutcome.DifferentAccount
        compose.onNode(hasText("Sign in") and hasClickAction()).performClick()
        compose.onNodeWithText("That's a different account. Sign in with the one you back up to.").performScrollTo().assertIsDisplayed()
        actions.outcome = AccountOutcome.SignedIn
        compose.onNode(hasText("Sign in") and hasClickAction()).performClick()
        compose.waitForIdle()
        assertEquals("again her@example.com secret", actions.calls.last())
        compose.onNodeWithText("Backed up").assertIsDisplayed()
    }

    /** A deletion still running on the server says so, not that Keel couldn't reach it (fifth review). */
    @Test fun aDeletionStillRunningSaysSo() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING).apply { leaves = LeaveOutcome.NOT_SETTLED; keeps = KeepOutcome.NOT_SETTLED }
        show(actions)
        compose.onNodeWithText("Stop syncing").performScrollTo().performClick()
        dialogButton("Stop syncing").performClick()
        compose.onNodeWithText("Keel hasn't heard yet whether your account was deleted. Try again in a few minutes.").performScrollTo().assertIsDisplayed()
    }

    @Test fun aWeakPasswordSaysSo() {
        val actions = FakeBackupSync(BackupSyncMode.CONNECTING).apply { outcome = AccountOutcome.WeakPassword }
        show(actions)
        compose.onNodeWithText("Create an account").performClick()
        fillIn("her@example.com", "pw")
        compose.onNode(hasText("Create account") and hasClickAction()).performClick()
        compose.onNodeWithText("Choose a stronger password, then try again.").assertIsDisplayed()
    }

    /** A deletion not settled: she can keep her account, and hears how that went. */
    @Test fun keepingTheAccountSaysHowItWent() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING)
        actions.status.value = actions.status.value.copy(deletionPending = true)
        show(actions)
        actions.keeps = KeepOutcome.OFFLINE
        compose.onNodeWithText("Keep my account").performClick()
        compose.onNodeWithText("Keel hasn't heard back from the server yet. Try again in a moment.").performScrollTo().assertIsDisplayed()
        actions.keeps = KeepOutcome.KEPT
        compose.onNodeWithText("Keep my account").performClick()
        compose.onNodeWithText("Your account is kept, and backing up starts again.").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Backed up").assertIsDisplayed()
    }

    @Test fun keepingAnAccountAlreadyDeletedSaysEverythingStays() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING).apply { keeps = KeepOutcome.ALREADY_DELETED }
        actions.status.value = actions.status.value.copy(deletionPending = true)
        show(actions)
        compose.onNodeWithText("Keep my account").performClick()
        compose.onNodeWithText("Your account had already been deleted. Everything stays on this phone.").assertIsDisplayed()
        compose.onNodeWithText("They stay on this phone too, and you can stop at any time.").assertIsDisplayed()
    }

    /**
     * Stop syncing tries to delete the account first; when it can't reach it, it offers to stop on
     * this phone keeping everything, and names a Health Connect deletion that can't be sent.
     */
    @Test fun stopSyncingThatCantReachTheAccountOffersToStopHere() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING).apply { leaves = LeaveOutcome.SIGNED_OUT }
        actions.status.value = actions.status.value.copy(needsSignIn = true, healthDeletionQueued = true)
        show(actions)
        compose.onNodeWithText("Stop syncing").performScrollTo().performClick()
        compose.onNodeWithText("This deletes your Keel account and the copy in it. Everything stays on this phone.").assertIsDisplayed()
        dialogButton("Stop syncing").performClick()
        compose.waitForIdle()
        // On the screen, not a second dialog.
        compose.onNodeWithText("Stop syncing on this phone?").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText(
            "Keel can't reach your account, so it can't delete it. Everything stays on this phone, and it stops syncing. If your account still exists, its copy stays there until you sign in and delete it. That includes the copy of your Health Connect data you asked to delete.",
        ).assertIsDisplayed()
        compose.onNode(hasText("Stop syncing") and hasClickAction() and hasText("Delete your account", substring = true).not())
            .performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(listOf("stop", "stopHere"), actions.calls)
    }

    /** The offer to stop on this phone goes once her session is back (sixth review). */
    @Test fun theOfferToStopHereGoesWhenHerSessionIsBack() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING).apply { leaves = LeaveOutcome.SIGNED_OUT }
        actions.status.value = actions.status.value.copy(needsSignIn = true)
        show(actions)
        compose.onNodeWithText("Stop syncing").performScrollTo().performClick()
        dialogButton("Stop syncing").performClick()
        compose.onNodeWithText("Stop syncing on this phone?").performScrollTo().assertIsDisplayed()
        actions.status.value = actions.status.value.copy(needsSignIn = false)   // signed in again
        compose.waitForIdle()
        actions.status.value = actions.status.value.copy(needsSignIn = true)    // lost again, later
        compose.waitForIdle()
        compose.onNodeWithText("Stop syncing on this phone?").assertDoesNotExist()
    }

    /**
     * A leaving action under way (started before she left the screen and came back): the screen
     * says so while it runs, with the rows off, and stops saying so when it's done (seventh review).
     */
    @Test fun aLeavingActionUnderWaySaysSoWhileItRuns() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING)
        actions.status.value = actions.status.value.copy(leaving = true)
        show(actions)
        compose.onNodeWithText("Keel is still working on that.").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Delete account").performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNode(hasText("Delete account") and hasAnyAncestor(isDialog())).assertDoesNotExist()
        actions.status.value = actions.status.value.copy(leaving = false)   // done, still signed in
        compose.waitForIdle()
        compose.onNodeWithText("Keel is still working on that.").assertDoesNotExist()
        compose.onNodeWithText("Delete account").performScrollTo().performClick()
        dialogButton("Delete account").assertExists()
    }

    /**
     * Her own action under way: no "still working" line (it's hers, just started), and a retry
     * clears the last message (the ninth review found neither tested).
     */
    @Test fun herOwnActionShowsNoStillWorkingLineAndARetryClearsTheMessage() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING).apply { leaves = LeaveOutcome.REFUSED }
        show(actions)
        compose.onNodeWithText("Delete account").performScrollTo().performClick()
        dialogButton("Delete account").performClick()
        compose.onNodeWithText("Nothing was deleted. Try again in a moment.").performScrollTo().assertIsDisplayed()
        actions.gate = kotlinx.coroutines.CompletableDeferred()
        compose.onNodeWithText("Delete account").performScrollTo().performClick()
        dialogButton("Delete account").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Nothing was deleted. Try again in a moment.").assertDoesNotExist()
        compose.onNodeWithText("Keel is still working on that.").assertDoesNotExist()
        actions.gate!!.complete(Unit)
        compose.waitForIdle()
        compose.onNodeWithText("Nothing was deleted. Try again in a moment.").performScrollTo().assertIsDisplayed()
    }

    /** The offer to stop on this phone survives a rotation (the state is null for a moment after). */
    @Test fun theOfferToStopHereSurvivesARotation() {
        val restoration = androidx.compose.ui.test.junit4.StateRestorationTester(compose)
        val actions = FakeBackupSync(BackupSyncMode.SYNCING).apply { leaves = LeaveOutcome.SIGNED_OUT }
        actions.status.value = actions.status.value.copy(needsSignIn = true)
        restoration.setContent { KeelThemeProvider { BackupSyncScreen(actions, onBack = {}) } }
        compose.onNodeWithText("Stop syncing").performScrollTo().performClick()
        dialogButton("Stop syncing").performClick()
        compose.onNodeWithText("Stop syncing on this phone?").performScrollTo().assertIsDisplayed()
        restoration.emulateSavedInstanceStateRestore()
        compose.onNodeWithText("Stop syncing on this phone?").performScrollTo().assertIsDisplayed()
    }

    /** Keeping the account while her session is lost says she signs in again, not that backups start. */
    @Test fun keepingTheAccountWithALostSessionSaysSignInAgain() {
        val actions = FakeBackupSync(BackupSyncMode.SYNCING)
        actions.status.value = actions.status.value.copy(deletionPending = true, needsSignIn = true)
        show(actions)
        compose.onNodeWithText("Keep my account").performClick()
        compose.onNodeWithText("Your account is kept. Sign in again to carry on backing up.").performScrollTo().assertIsDisplayed()
    }
}
