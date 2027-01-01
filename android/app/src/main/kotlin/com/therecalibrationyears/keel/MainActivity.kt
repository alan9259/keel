package com.therecalibrationyears.keel

import android.content.Intent
import android.os.Bundle
import android.os.Build
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.graphics.toArgb
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import java.io.IOException
import com.therecalibrationyears.keel.domain.StoreOpening
import com.therecalibrationyears.keel.settings.StoreRecoveryScreen
import com.therecalibrationyears.keel.designsystem.ColourMode
import com.therecalibrationyears.keel.designsystem.KeelTheme
import com.therecalibrationyears.keel.designsystem.KeelThemeProvider
import com.therecalibrationyears.keel.designsystem.ThemeCatalog
import com.therecalibrationyears.keel.designsystem.isDarkAppearance

/** A `FragmentActivity` (plan §1.1) because Android's biometric prompt is shown from one. */
class MainActivity : FragmentActivity() {
    /**
     * Keel is the app in front. False while the app switcher (or another app's screen, such as
     * a permission prompt) is over it, even when Android keeps Keel resumed underneath, as it
     * does for the switcher's live card (Android 10+).
     */
    private val inFront = mutableStateOf(true)

    override fun onTopResumedActivityChanged(isTopResumedActivity: Boolean) {
        super.onTopResumedActivityChanged(isTopResumedActivity)
        inFront.value = isTopResumedActivity
    }

    override fun onResume() {
        super.onResume()
        if (Build.VERSION.SDK_INT < 29) inFront.value = true // no top-resumed callback before 10
    }

    override fun onPause() {
        super.onPause()
        inFront.value = false
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleReminderTap(intent)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        val app = application as KeelApplication
        val container = app.containerOrNull
        val preview = DebugHarness.storeRecovery(intent)
        if (container == null || preview != null) {
            showStoreRecovery(app, preview, savedInstanceState)
            return
        }
        val controller = container.controller
        installSplashScreen().setKeepOnScreenCondition { !controller.isReady }
        super.onCreate(savedInstanceState)
        DebugHarness.apply(intent, firstCreation = savedInstanceState == null)
        // In the app's scope: a recreated activity mustn't cut the launch actions off part way.
        container.appScope.launch(kotlinx.coroutines.Dispatchers.Main) { DebugHarness.seed(container) }
        if (savedInstanceState == null) handleReminderTap(intent)
        container.biometrics.attach(this)
        container.healthPermissions.attach(this)
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.CREATED) {
                controller.lock.state.collect { hideInRecents(it?.isEnabled == true) }
            }
        }
        setContent {
            val appearance by controller.appearance.collectAsStateWithLifecycle()
            val themeId = DebugHarness.themeId ?: appearance?.themeId ?: ThemeCatalog.DEFAULT_ID
            val colourMode = DebugHarness.colourMode ?: ColourMode.fromRaw(appearance?.colourModeRaw)
            SystemBarsFollowKeel(themeId, colourMode)
            KeelThemeProvider(themeId = themeId, colourMode = colourMode, hapticsEnabled = appearance?.haptics ?: true) {
                if (!DebugHarness.content()) KeelRoot(controller, inFront = inFront.value)
            }
        }
    }

    /**
     * Her databases won't open (or a debug preview): "Keel can't open your entries" instead of the
     * app (iOS `StoreRecoveryRoot`), in her theme and colour mode. When Try again, coming back to
     * Keel or Start fresh opens them, the activity starts again as the app.
     */
    private fun showStoreRecovery(app: KeelApplication, preview: StoreOpening.Reason?, savedInstanceState: Bundle?) {
        val appearance = app.appearance.stateIn(lifecycleScope, SharingStarted.Eagerly, null)
        installSplashScreen().setKeepOnScreenCondition { appearance.value == null }
        super.onCreate(savedInstanceState)
        DebugHarness.apply(intent)
        // Leaving the preview: a plain intent, so starting again doesn't show it again.
        val leavePreview = {
            setIntent(Intent(this, MainActivity::class.java))
            recreate()
        }
        setContent {
            val saved by appearance.collectAsStateWithLifecycle()
            val state by app.launch.state.collectAsStateWithLifecycle()
            val failed = state as? AppLaunch.State.Failed
            val themeId = DebugHarness.themeId ?: saved?.themeId ?: ThemeCatalog.DEFAULT_ID
            val colourMode = DebugHarness.colourMode ?: ColourMode.fromRaw(saved?.colourModeRaw)
            SystemBarsFollowKeel(themeId, colourMode)
            KeelThemeProvider(themeId = themeId, colourMode = colourMode, hapticsEnabled = saved?.haptics ?: true) {
                PhoneWidth {
                    StoreRecoveryScreen(
                        reason = preview ?: failed?.failure?.reason ?: StoreOpening.Reason.COULD_NOT_OPEN,
                        retryFailed = preview == null && failed?.retryFailed == true,
                        info = app.appInfo,
                        onTryAgain = { if (preview != null) leavePreview() else app.launch.retry(userInitiated = true) },
                        onStartFresh = {
                            when {
                                preview != null -> { leavePreview(); true }
                                else -> try {
                                    app.launch.startFresh()
                                    true
                                } catch (_: IOException) {
                                    false
                                }
                            }
                        },
                    )
                }
            }
        }
        if (preview == null) {
            lifecycleScope.launch {
                app.launch.state.first { it is AppLaunch.State.Opened }
                recreate()
            }
        }
    }
}

/**
 * While the lock is on, Keel's screen stays out of the app switcher (iOS covers it while
 * inactive; plan D16): Android 13+ shows a blank card; before 13 the window is marked secure,
 * which also blocks screenshots of Keel.
 */
private fun MainActivity.hideInRecents(on: Boolean) {
    if (Build.VERSION.SDK_INT >= 33) {
        setRecentsScreenshotEnabled(!on)
    } else if (on) {
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    } else {
        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }
}

/**
 * A tap on a medication reminder's body marks the dose taken, as on iOS (D20). The intent is
 * then replaced, so recreating the screen can't log it twice.
 */
private fun MainActivity.handleReminderTap(intent: Intent?) {
    // An older reminder tapped while her databases won't open: there's nothing to log it to.
    val controller = (application as KeelApplication).containerOrNull?.controller ?: return
    if (intent?.action == ReminderPoster.ACTION_TAP_CHECK_IN) {
        setIntent(Intent(this, MainActivity::class.java))
        controller.checkInFromReminder.value = true
        return
    }
    if (intent?.action != ReminderPoster.ACTION_TAP_MEDICATION) return
    val payload = com.therecalibrationyears.keel.platform.ReminderPayload.from(intent) ?: return
    val medicationId = payload.medicationId ?: return
    setIntent(Intent(this, MainActivity::class.java))
    lifecycleScope.launch { controller.markMedicationTaken(medicationId, payload.slotId, controller.reminders.doseDay(payload)) }
}

/**
 * Status and navigation bars follow Keel's colour mode and theme, not the system's: the
 * page draws behind them (edge-to-edge), so their icons must contrast with it. With
 * 3-button navigation (Android 9 and similar) the bar gets a scrim of the page colour.
 */
@Composable
internal fun ComponentActivity.SystemBarsFollowKeel(themeId: String, colourMode: ColourMode) {
    val systemDark = isSystemInDarkTheme()
    val dark = isDarkAppearance(themeId, colourMode, systemDark)
    val scrim = KeelTheme.resolve(themeId, colourMode.isDark(systemDark)).background.copy(alpha = 0.9f).toArgb()
    DisposableEffect(dark, scrim) {
        val transparent = android.graphics.Color.TRANSPARENT
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.auto(transparent, transparent) { dark },
            navigationBarStyle = SystemBarStyle.auto(scrim, scrim) { dark },
        )
        onDispose {}
    }
}
