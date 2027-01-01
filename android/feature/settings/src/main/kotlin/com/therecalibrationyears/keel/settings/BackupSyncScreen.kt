package com.therecalibrationyears.keel.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.therecalibrationyears.keel.designsystem.KeelDateFormats
import com.therecalibrationyears.keel.designsystem.KeelFont
import com.therecalibrationyears.keel.designsystem.KeelHapticKind
import com.therecalibrationyears.keel.designsystem.KeelHaptics
import com.therecalibrationyears.keel.designsystem.KeelIcons
import com.therecalibrationyears.keel.designsystem.LocalKeelTheme
import com.therecalibrationyears.keel.designsystem.Radius
import com.therecalibrationyears.keel.designsystem.components.KeelPrimaryButton
import com.therecalibrationyears.keel.designsystem.components.KeelScreen
import com.therecalibrationyears.keel.designsystem.components.KeelSecondaryButton
import com.therecalibrationyears.keel.designsystem.components.KeelSegmented
import com.therecalibrationyears.keel.designsystem.components.KeelTextField
import com.therecalibrationyears.keel.designsystem.components.KeelToggleRow
import java.time.Instant
import java.time.ZoneId
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch

/** Where her backup is (iOS `SyncMode`, as Back up and sync shows it). */
enum class BackupSyncMode { LOCAL_ONLY, CONNECTING, UPLOADING, SYNCING, PAUSED }

/**
 * What Back up and sync shows: [deletionPending] while a deletion she asked for isn't settled,
 * [needsSignIn] once her session was found gone.
 */
data class BackupSyncStatus(
    val mode: BackupSyncMode,
    val healthUploadOn: Boolean,
    val lastSyncedAt: Instant?,
    val deletionPending: Boolean = false,
    val needsSignIn: Boolean = false,
    /** Health Connect deletions she asked for that haven't reached the server. */
    val healthDeletionQueued: Boolean = false,
    /** A leaving action is under way (perhaps started before she left the screen and came back). */
    val leaving: Boolean = false,
)

/** How signing in or making an account went. */
sealed interface AccountOutcome {
    data object SignedIn : AccountOutcome
    /** She confirms her address first: the server has emailed her a link. */
    data object ConfirmEmail : AccountOutcome
    data object Offline : AccountOutcome
    /** The server said no: a wrong password, an address not confirmed yet, or one already taken. */
    data object Refused : AccountOutcome
    /** Making an account: the server wants a stronger password. */
    data object WeakPassword : AccountOutcome
    /** Signing in again: to another account than the one this phone backs up to. */
    data object DifferentAccount : AccountOutcome
}

/** How stopping sync or deleting the account went. */
enum class LeaveOutcome {
    DONE,
    /** No answer: the request may or may not have arrived, so the deletion isn't settled. */
    OFFLINE,
    /** Her session is gone and the account is still there: she signs in again first. */
    SIGNED_OUT,
    /** The server answered, and nothing was deleted. */
    REFUSED,
    /** The server answered that the deletion may still be running. */
    NOT_SETTLED,
    /** Another leaving action is still under way (she came back to the screen). */
    ALREADY_LEAVING,
}

/** How "Keep my account" went. */
enum class KeepOutcome {
    /** Nothing was deleted: backups start again. */
    KEPT,
    /** The server had deleted it: this phone stopped syncing, keeping everything. */
    ALREADY_DELETED,
    /** No answer: nothing changed. */
    OFFLINE,
    /** The deletion may still be running: nothing changed. */
    NOT_SETTLED,
    /** Another leaving action is still under way. */
    ALREADY_LEAVING,
    /** Nothing was pending any more (another action settled it): nothing to say. */
    NOTHING_PENDING,
}

/** What Back up and sync asks of the app (plan P3c; the iOS screen reads `AppEnvironment`). */
interface BackupSyncActions {
    val status: Flow<BackupSyncStatus>
    val zone: ZoneId
    suspend fun chooseToSync()
    suspend fun cancelConnecting()
    suspend fun signIn(email: String, password: String): AccountOutcome
    suspend fun createAccount(email: String, password: String): AccountOutcome
    /** Her session was lost: signs in again, to the account this phone backs up to only. */
    suspend fun signInAgain(email: String, password: String): AccountOutcome
    fun backUpNow()
    suspend fun setHealthUpload(on: Boolean)
    /** Her changes not on the server yet. */
    suspend fun unsentCount(): Int
    /** Deletes her account and its copy, keeping this phone's. */
    suspend fun stopSyncing(): LeaveOutcome
    /** Removes her entries from this phone and signs out. Runs to the end in the app's scope. */
    fun signOut()
    /** Deletes her account, its copy and this phone's. */
    suspend fun deleteAccount(): LeaveOutcome
    /** A deletion not settled: she keeps her account after all, if it's still there. */
    suspend fun keepAccount(): KeepOutcome
    /**
     * Her session is gone and her account may be too: this phone stops syncing and keeps everything;
     * the account, if it's still there, keeps its copy until she signs in and deletes it.
     */
    suspend fun stopSyncingHere(): LeaveOutcome
}

private enum class AccountForm { SIGN_IN, CREATE_ACCOUNT }

private sealed interface Question {
    data object StopSyncing : Question
    data class SignOut(val warning: String?) : Question
    data object DeleteAccount : Question
}

private fun accountMessage(outcome: AccountOutcome, signingIn: Boolean): String? = when (outcome) {
    AccountOutcome.SignedIn, AccountOutcome.ConfirmEmail -> null
    AccountOutcome.Offline -> "Keel couldn't reach the server. Check your connection, or try again in a moment."
    AccountOutcome.WeakPassword -> "Choose a stronger password, then try again."
    AccountOutcome.DifferentAccount -> "That's a different account. Sign in with the one you back up to."
    AccountOutcome.Refused -> if (signingIn) {
        "That email and password don't match an account, or the address isn't confirmed yet."
    } else {
        "Keel couldn't make your account just now. Try again in a moment."
    }
}

/**
 * Port of iOS `BackupSyncView` (plan P3c): her account, the backup's state, the Health Connect
 * switch, and leaving (stop syncing, sign out, delete account; D5, D10, D14). Only in builds with a
 * backend (debug against the dev project until P5); release builds don't show it. The wording is a
 * draft awaiting the owner's sign-off.
 */
@Composable
fun BackupSyncScreen(actions: BackupSyncActions, onBack: () -> Unit) {
    val status by actions.status.collectAsStateWithLifecycle(null)
    val scope = rememberCoroutineScope()
    var form by rememberSaveable { mutableStateOf(AccountForm.SIGN_IN) }
    var email by rememberSaveable { mutableStateOf("") }
    // Never saved with the screen's state: it would sit in the saved instance state.
    var password by remember { mutableStateOf("") }
    var working by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    // Stop syncing found her session gone and couldn't delete the account: offer to stop on this
    // phone, on the screen (as iOS, where a second dialog could be lost; fifth review).
    var offerStopHere by rememberSaveable { mutableStateOf(false) }
    // The offer is for the Stop syncing that just found her session gone: once it's back (or she's
    // left), it goes (sixth review).
    // Keyed on a known false: the state is null for a moment after a rotation, which must keep it.
    LaunchedEffect(status?.needsSignIn) { if (status?.needsSignIn == false) offerStopHere = false }
    var confirmSent by rememberSaveable { mutableStateOf<String?>(null) }
    var asking by remember { mutableStateOf<Question?>(null) }

    fun submit() {
        if (working) return
        working = true
        message = null
        val address = email.trim()
        val chosen = form
        scope.launch {
            try {
                val outcome = if (chosen == AccountForm.SIGN_IN) actions.signIn(address, password) else actions.createAccount(address, password)
                when (outcome) {
                    AccountOutcome.SignedIn -> password = ""
                    AccountOutcome.ConfirmEmail -> {
                        password = ""
                        confirmSent = address
                    }
                    else -> message = accountMessage(outcome, signingIn = chosen == AccountForm.SIGN_IN)
                }
            } finally {
                working = false
            }
        }
    }

    fun signInAgain() {
        if (working) return
        working = true
        message = null
        scope.launch {
            try {
                val outcome = actions.signInAgain(email.trim(), password)
                if (outcome == AccountOutcome.SignedIn) password = ""
                message = accountMessage(outcome, signingIn = true)
            } finally {
                working = false
            }
        }
    }

    fun leave(stopping: Boolean = false, work: suspend () -> LeaveOutcome) {
        if (leaving) return
        leaving = true
        offerStopHere = false
        message = null
        scope.launch {
            try {
                val outcome = work()
                if (stopping && outcome == LeaveOutcome.SIGNED_OUT) {
                    message = null
                    offerStopHere = true   // it couldn't delete the account: offer to stop here
                    return@launch
                }
                message = when (outcome) {
                    LeaveOutcome.DONE -> null
                    LeaveOutcome.OFFLINE -> "Keel couldn't reach the server, so it doesn't know yet whether your account was deleted. Try again when you're connected."
                    LeaveOutcome.SIGNED_OUT -> "Keel can't reach your account. Sign in again to delete it, or stop syncing to keep everything on this phone."
                    LeaveOutcome.REFUSED -> "Nothing was deleted. Try again in a moment."
                    LeaveOutcome.NOT_SETTLED -> "Keel hasn't heard yet whether your account was deleted. Try again in a few minutes."
                    LeaveOutcome.ALREADY_LEAVING -> null   // one is under way: the line above the rows says so
                }
            } finally {
                leaving = false
            }
        }
    }

    fun keepAccount() {
        if (leaving) return
        leaving = true
        message = null
        scope.launch {
            try {
                message = when (actions.keepAccount()) {
                    KeepOutcome.KEPT -> if (status?.needsSignIn == true) {
                        "Your account is kept. Sign in again to carry on backing up."
                    } else {
                        "Your account is kept, and backing up starts again."
                    }
                    KeepOutcome.ALREADY_DELETED -> "Your account had already been deleted. Everything stays on this phone."
                    KeepOutcome.OFFLINE -> "Keel hasn't heard back from the server yet. Try again in a moment."
                    KeepOutcome.NOT_SETTLED -> "Keel hasn't heard yet whether your account was deleted. Try again in a few minutes."
                    KeepOutcome.ALREADY_LEAVING -> null
                    KeepOutcome.NOTHING_PENDING -> null
                }
            } finally {
                leaving = false
            }
        }
    }

    KeelScreen(title = "Back up and sync", onBack = onBack) {
        val current = status ?: return@KeelScreen
        when (current.mode) {
            BackupSyncMode.LOCAL_ONLY -> Intro(message) { message = null; scope.launch { actions.chooseToSync() } }
            BackupSyncMode.CONNECTING -> AccountSection(
                confirmSent = confirmSent,
                form = form,
                email = email,
                password = password,
                working = working,
                message = message,
                onForm = { form = it; message = null },
                onEmail = { email = it },
                onPassword = { password = it },
                onSubmit = ::submit,
                onSignInAfterConfirm = { confirmSent = null; form = AccountForm.SIGN_IN },
                onNotNow = {
                    scope.launch { actions.cancelConnecting() }
                    confirmSent = null
                    message = null
                },
            )
            else -> SignedIn(
                current, actions.zone, message, leaving || current.leaving, ownLeaving = leaving,
                stopHere = if (offerStopHere && current.needsSignIn && !current.deletionPending) {
                    {
                        StopHereCard(current.healthDeletionQueued, leaving, onStop = { leave(work = actions::stopSyncingHere) }) { offerStopHere = false }
                    }
                } else {
                    null
                },
                signInAgain = {
                    SignInAgainForm(email, password, working, onEmail = { email = it }, onPassword = { password = it }, onSubmit = ::signInAgain)
                },
                onBackUpNow = actions::backUpNow,
                onKeepAccount = ::keepAccount,
                onHealth = { on -> scope.launch { actions.setHealthUpload(on); actions.backUpNow() } },
                onStopSyncing = { asking = Question.StopSyncing },
                onSignOut = {
                    scope.launch {
                        val unsent = actions.unsentCount()
                        asking = Question.SignOut(
                            when {
                                current.deletionPending ->
                                    "Your account may already be deleted. If you sign out now, the entries on this phone are deleted too, and there may be no other copy."
                                unsent > 0 -> "Some changes haven't backed up yet. If you sign out now, they'll be lost."
                                current.needsSignIn ->
                                    "Keel can't check your account until you sign in again. If you sign out now, the entries on this phone are deleted."
                                else -> null
                            },
                        )
                    }
                },
                onDeleteAccount = { asking = Question.DeleteAccount },
            )
        }
    }

    asking?.let { question ->
        val dismiss = { asking = null }
        when (question) {
            Question.StopSyncing -> Confirm(
                "Stop syncing?", "This deletes your Keel account and the copy in it. Everything stays on this phone.", "Stop syncing", dismiss,
            ) { leave(stopping = true, work = actions::stopSyncing) }
            is Question.SignOut -> Confirm(
                "Sign out?",
                question.warning ?: "Your entries leave this phone. They're safe in your account, and come back when you sign in again.",
                if (question.warning != null) "Sign out anyway" else "Sign out",
                dismiss,
            ) { actions.signOut() }
            Question.DeleteAccount -> Confirm(
                "Delete your account?",
                "This deletes your Keel account, the copy in it, and everything on this phone. You'll start again from the beginning.",
                "Delete account",
                dismiss,
            ) { leave(work = actions::deleteAccount) }
        }
    }
}

// Local-only

@Composable
private fun Intro(message: String?, onStart: () -> Unit) {
    val theme = LocalKeelTheme.current
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Text(
            "Keep a copy of your entries in a Keel account. If you lose this phone, or use another one, your entries come with you.",
            style = KeelFont.bodyLarge, color = theme.text,
        )
        Text("They stay on this phone too, and you can stop at any time.", style = KeelFont.body, color = theme.muted)
        KeelPrimaryButton("Back up and sync", Modifier.padding(top = 4.dp), onClick = onStart)
        message?.let { Text(it, style = KeelFont.caption, color = theme.attention) }
    }
}

// Signing in

@Composable
private fun AccountSection(
    confirmSent: String?,
    form: AccountForm,
    email: String,
    password: String,
    working: Boolean,
    message: String?,
    onForm: (AccountForm) -> Unit,
    onEmail: (String) -> Unit,
    onPassword: (String) -> Unit,
    onSubmit: () -> Unit,
    onSignInAfterConfirm: () -> Unit,
    onNotNow: () -> Unit,
) {
    val theme = LocalKeelTheme.current
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        if (confirmSent != null) {
            Text("Check your email", Modifier.semantics { heading() }, style = KeelFont.serif(22.sp), color = theme.text)
            Text(
                "We've sent a link to $confirmSent. Open it to confirm your address, then come back and sign in.",
                style = KeelFont.body, color = theme.text,
            )
            KeelPrimaryButton("Sign in", onClick = onSignInAfterConfirm)
        } else {
            KeelSegmented(
                options = listOf("Sign in", "Create an account"),
                selection = if (form == AccountForm.SIGN_IN) 0 else 1,
                onSelect = { onForm(if (it == 0) AccountForm.SIGN_IN else AccountForm.CREATE_ACCOUNT) },
            )
            KeelTextField(
                label = "Email", value = email, onValueChange = onEmail, placeholder = "you@example.com",
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, autoCorrectEnabled = false),
                contentType = ContentType.EmailAddress,
            )
            KeelTextField(
                label = "Password", value = password, onValueChange = onPassword, isSecure = true,
                contentType = if (form == AccountForm.SIGN_IN) ContentType.Password else ContentType.NewPassword,
            )
            message?.let { Text(it, style = KeelFont.caption, color = theme.attention) }
            KeelPrimaryButton(
                if (form == AccountForm.SIGN_IN) "Sign in" else "Create account",
                isEnabled = !working && email.contains("@") && password.isNotEmpty(),
                onClick = onSubmit,
            )
        }
        KeelSecondaryButton("Not now", onClick = onNotNow)
    }
}

// Signed in

/** Her session was lost: her email and password again, for the account this phone backs up to. */
@Composable
private fun SignInAgainForm(
    email: String,
    password: String,
    working: Boolean,
    onEmail: (String) -> Unit,
    onPassword: (String) -> Unit,
    onSubmit: () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        KeelTextField(
            label = "Email", value = email, onValueChange = onEmail, placeholder = "you@example.com",
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, autoCorrectEnabled = false),
            contentType = ContentType.EmailAddress,
        )
        KeelTextField(label = "Password", value = password, onValueChange = onPassword, isSecure = true, contentType = ContentType.Password)
        KeelPrimaryButton("Sign in", isEnabled = !working && email.contains("@") && password.isNotEmpty(), onClick = onSubmit)
    }
}

@Composable
private fun SignedIn(
    status: BackupSyncStatus,
    zone: ZoneId,
    message: String?,
    leaving: Boolean,
    ownLeaving: Boolean,
    stopHere: (@Composable () -> Unit)?,
    signInAgain: @Composable () -> Unit,
    onBackUpNow: () -> Unit,
    onKeepAccount: () -> Unit,
    onHealth: (Boolean) -> Unit,
    onStopSyncing: () -> Unit,
    onSignOut: () -> Unit,
    onDeleteAccount: () -> Unit,
) {
    val theme = LocalKeelTheme.current
    val context = LocalContext.current
    val formats = remember(zone) { KeelDateFormats(context, zone = zone) }
    val title = when {
        status.deletionPending -> "Deleting your account"
        status.needsSignIn -> "Sign in again"
        status.mode == BackupSyncMode.SYNCING -> "Backed up"
        status.mode == BackupSyncMode.PAUSED -> "Backup is paused"
        else -> "Backing up your entries"
    }
    val detail = when {
        status.deletionPending -> "Keel hasn't heard yet whether your account was deleted. Try again below, or keep your account."
        status.needsSignIn -> "Keel can't reach your account until you sign in again. Your entries are safe on this phone."
        else -> modeDetail(status, formats)
    }
    Column(verticalArrangement = Arrangement.spacedBy(22.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(title, Modifier.semantics { heading() }, style = KeelFont.serif(22.sp), color = theme.text)
            Text(detail, style = KeelFont.body, color = theme.muted)
        }
        when {
            // Passes wait; Stop syncing or Delete account below asks again, or she keeps it.
            status.deletionPending -> KeelSecondaryButton("Keep my account", onClick = { if (!leaving) onKeepAccount() })
            status.needsSignIn -> signInAgain()
            else -> KeelSecondaryButton("Back up now", onClick = onBackUpNow)
        }
        HealthAndAccount(status, message, leaving, ownLeaving, stopHere, onHealth, onStopSyncing, onSignOut, onDeleteAccount)
    }
}

/** Stop syncing on this phone: her session is gone, so it can't delete the account (iOS `stopHereCard`). */
@Composable
private fun StopHereCard(healthDeletionQueued: Boolean, leaving: Boolean, onStop: () -> Unit, onNotNow: () -> Unit) {
    val theme = LocalKeelTheme.current
    val shape = RoundedCornerShape(Radius.card)
    Column(
        Modifier.fillMaxWidth().clip(shape).background(theme.card).border(1.dp, theme.border, shape).padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("Stop syncing on this phone?", Modifier.semantics { heading() }, style = KeelFont.serif(18.sp), color = theme.text)
        Text(
            "Keel can't reach your account, so it can't delete it. Everything stays on this phone, and it stops syncing. If your account still exists, its copy stays there until you sign in and delete it." +
                if (healthDeletionQueued) " That includes the copy of your Health Connect data you asked to delete." else "",
            style = KeelFont.body, color = theme.text,
        )
        KeelPrimaryButton("Stop syncing", isEnabled = !leaving, onClick = onStop)
        KeelSecondaryButton("Not now", onClick = onNotNow)
    }
}

private fun modeDetail(status: BackupSyncStatus, formats: KeelDateFormats): String {
    return when (status.mode) {
        BackupSyncMode.PAUSED -> "Your entries are safe on this phone, and back up again when it resumes."
        BackupSyncMode.SYNCING -> status.lastSyncedAt?.let { "Last backed up ${formats.dateAndTime(it)}." } ?: "Your entries are in your account."
        else -> "This can take a little while. You can keep using Keel."
    }
}

@Composable
private fun HealthAndAccount(
    status: BackupSyncStatus,
    message: String?,
    leaving: Boolean,
    /** This screen's own action is under way (not one started before she came back). */
    ownLeaving: Boolean,
    stopHere: (@Composable () -> Unit)?,
    onHealth: (Boolean) -> Unit,
    onStopSyncing: () -> Unit,
    onSignOut: () -> Unit,
    onDeleteAccount: () -> Unit,
) {
    val theme = LocalKeelTheme.current
    Column(verticalArrangement = Arrangement.spacedBy(22.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Group("Health Connect") {
                KeelToggleRow(
                    title = "Back up Health Connect data", checked = status.healthUploadOn, onCheckedChange = onHealth,
                    detail = "A copy of what Keel reads from Health Connect", detailStyle = KeelFont.caption,
                    contentPadding = PaddingValues(14.dp),
                    leading = { Icon(KeelIcons.heart, contentDescription = null, tint = theme.accent, modifier = Modifier.width(24.dp).size(20.dp)) },
                )
            }
            Text(
                "This is kept apart from your entries. You can turn it off at any time, and the copy in your account is deleted.",
                Modifier.padding(horizontal = 4.dp), style = KeelFont.caption, color = theme.muted,
            )
        }

        message?.let { Text(it, style = KeelFont.caption, color = theme.attention) }
        // Started before she left the screen and came back (iOS the same).
        if (status.leaving && !ownLeaving) Text("Keel is still working on that.", style = KeelFont.caption, color = theme.muted)

        // As iOS: after the Health group and the message, before her account's rows.
        stopHere?.invoke()

        Group("Your account") {
            ActionRow("Stop syncing", "Delete your account and its copy. Everything stays on this phone.", !leaving, onStopSyncing)
            RowDivider()
            ActionRow("Sign out", "Remove your entries from this phone. They stay in your account.", !leaving, onSignOut)
            RowDivider()
            ActionRow("Delete account", "Delete your account, its copy and everything on this phone.", !leaving, onDeleteAccount)
        }
    }
}

// Pieces

@Composable
private fun Group(title: String, content: @Composable ColumnScope.() -> Unit) {
    val theme = LocalKeelTheme.current
    val shape = RoundedCornerShape(Radius.card)
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SectionEyebrow(title, Modifier.padding(start = 4.dp), tracking = 1.sp)
        Column(Modifier.fillMaxWidth().clip(shape).background(theme.card).border(1.dp, theme.border, shape), content = content)
    }
}

@Composable
private fun RowDivider() = Box(Modifier.fillMaxWidth().height(1.dp).background(LocalKeelTheme.current.border))

@Composable
private fun ActionRow(title: String, subtitle: String, enabled: Boolean, onClick: () -> Unit) {
    val theme = LocalKeelTheme.current
    val haptic = KeelHaptics.rememberPerformer()
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp).alpha(if (enabled) 1f else 0.5f)
            .clickable(enabled = enabled, role = Role.Button) { haptic(KeelHapticKind.LIGHT); onClick() }.padding(14.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = KeelFont.body, color = theme.attention)
            Text(subtitle, style = KeelFont.caption, color = theme.muted)
        }
        Icon(KeelIcons.chevronRight, contentDescription = null, tint = theme.muted, modifier = Modifier.size(20.dp))
    }
}

@Composable
private fun Confirm(title: String, text: String, action: String, onDismiss: () -> Unit, onConfirm: () -> Unit) {
    val theme = LocalKeelTheme.current
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = theme.card,
        title = { Text(title, style = KeelFont.serif(20.sp), color = theme.heading) },
        text = { Text(text, style = KeelFont.body, color = theme.text) },
        confirmButton = {
            TextButton(onClick = { onDismiss(); onConfirm() }) { Text(action, style = KeelFont.button, color = theme.attention) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel", style = KeelFont.button, color = theme.text) } },
    )
}
