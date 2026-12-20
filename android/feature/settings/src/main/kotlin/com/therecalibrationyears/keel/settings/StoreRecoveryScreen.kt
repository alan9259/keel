package com.therecalibrationyears.keel.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.therecalibrationyears.keel.designsystem.KeelFont
import com.therecalibrationyears.keel.designsystem.KeelIcons
import com.therecalibrationyears.keel.designsystem.LocalKeelTheme
import com.therecalibrationyears.keel.designsystem.Spacing
import com.therecalibrationyears.keel.designsystem.components.KeelPrimaryButton
import com.therecalibrationyears.keel.designsystem.components.KeelSecondaryButton
import com.therecalibrationyears.keel.designsystem.components.KeelTextLink
import com.therecalibrationyears.keel.domain.FeedbackMail
import com.therecalibrationyears.keel.domain.StoreOpening

/**
 * "Keel can't open your entries" (port of iOS `StoreRecoveryView`), shown instead of the app
 * when her databases can't be opened at launch. Says plainly that her entries are still on the
 * phone and unchanged, why if we know (storage), and what she can do. Keel also tries again by
 * itself whenever she comes back to it (`KeelApplication`).
 *
 * [onStartFresh] returns false if the old databases couldn't be moved aside (nothing changed).
 */
@Composable
fun StoreRecoveryScreen(
    reason: StoreOpening.Reason,
    retryFailed: Boolean,
    info: AppInfo,
    onTryAgain: () -> Unit,
    onStartFresh: () -> Boolean,
) {
    val theme = LocalKeelTheme.current
    val context = LocalContext.current
    val lowStorage = reason == StoreOpening.Reason.LOW_STORAGE
    var confirmStartFresh by rememberSaveable { mutableStateOf(false) }
    var startFreshFailed by rememberSaveable { mutableStateOf(false) }
    var showNoMailApp by rememberSaveable { mutableStateOf(false) }

    Column(
        Modifier
            .fillMaxSize()
            .background(theme.background)
            .windowInsetsPadding(WindowInsets.safeDrawing)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = Spacing.screenH)
            .padding(bottom = Spacing.lg),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(
            Modifier.widthIn(max = 480.dp).fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(Spacing.lg),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Icon(
                if (lowStorage) KeelIcons.storage else KeelIcons.book, contentDescription = null,
                tint = theme.accent, modifier = Modifier.padding(top = Spacing.xxl).size(40.dp),
            )
            Text(
                StoreRecoveryCopy.TITLE, Modifier.semantics { heading() },
                style = KeelFont.h2, color = theme.heading, textAlign = TextAlign.Center,
            )
            StoreRecoveryCopy.body(lowStorage).forEach { paragraph ->
                Text(paragraph, style = KeelFont.bodyLarge, color = theme.text, textAlign = TextAlign.Center)
            }
            if (retryFailed) {
                Text(StoreRecoveryCopy.STILL_NOT_OPENING, style = KeelFont.body, color = theme.attention, textAlign = TextAlign.Center)
            }
            Column(
                Modifier.padding(top = Spacing.md),
                verticalArrangement = Arrangement.spacedBy(Spacing.md),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                KeelPrimaryButton("Try again", onClick = onTryAgain)
                KeelSecondaryButton("Email support") {
                    if (!context.openMailDraft(FeedbackMail.Kind.SUPPORT, info)) showNoMailApp = true
                }
                KeelTextLink("Start fresh") { confirmStartFresh = true }
            }
        }
    }

    if (confirmStartFresh) {
        AlertDialog(
            onDismissRequest = { confirmStartFresh = false },
            containerColor = theme.card,
            title = { Text("Start fresh?", style = KeelFont.serif(20.sp), color = theme.heading) },
            text = { Text(StoreRecoveryCopy.START_FRESH_MESSAGE, style = KeelFont.body, color = theme.text) },
            confirmButton = {
                TextButton(onClick = {
                    confirmStartFresh = false
                    if (!onStartFresh()) startFreshFailed = true
                }) { Text("Start fresh", style = KeelFont.sans(15.sp, FontWeight.Medium), color = theme.attention) }
            },
            dismissButton = {
                TextButton(onClick = { confirmStartFresh = false }) { Text("Cancel", style = KeelFont.sans(15.sp), color = theme.muted) }
            },
        )
    }
    if (startFreshFailed) {
        AlertDialog(
            onDismissRequest = { startFreshFailed = false },
            containerColor = theme.card,
            title = { Text("Keel couldn't start fresh", style = KeelFont.serif(20.sp), color = theme.heading) },
            text = { Text("Nothing was changed. Try again, or email us and we'll help.", style = KeelFont.body, color = theme.text) },
            confirmButton = {
                TextButton(onClick = { startFreshFailed = false }) { Text("OK", style = KeelFont.sans(15.sp), color = theme.accent) }
            },
        )
    }
    if (showNoMailApp) NoMailAppDialog(onDismiss = { showNoMailApp = false })
}

/** The recovery screen's longer wording (iOS keeps it as `StoreRecoveryView` statics). */
object StoreRecoveryCopy {
    const val TITLE = "Keel can't open your entries"

    fun body(lowStorage: Boolean): List<String> = if (lowStorage) {
        listOf(
            "Your phone is almost out of space, and Keel needs a little room to open your entries after an update. They're safe on this phone and haven't been changed.",
            "Free up some space on your phone, then try again.",
        )
    } else {
        listOf(
            "Something is stopping Keel from opening your entries. They're still on this phone and haven't been changed.",
            "Try again, and if it keeps happening, email us and we'll help.",
        )
    }

    const val STILL_NOT_OPENING = "Still not opening. Your entries are unchanged."

    const val START_FRESH_MESSAGE = "Keel will open empty. Your current entries are moved aside on this phone, not deleted, so we can help you get them back."
}
