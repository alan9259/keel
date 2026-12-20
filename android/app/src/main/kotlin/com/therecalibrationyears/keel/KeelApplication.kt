package com.therecalibrationyears.keel

import android.app.Application
import android.content.Intent
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.preferencesDataStoreFile
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import com.therecalibrationyears.keel.data.SettingsStore
import com.therecalibrationyears.keel.data.StoreOpener
import com.therecalibrationyears.keel.settings.AppInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine

class KeelApplication : Application() {
    /** Keel's preferences file, one per process; her theme is read from it before her databases open. */
    lateinit var preferences: DataStore<Preferences>
        private set
    lateinit var settings: SettingsStore
        private set
    lateinit var appInfo: AppInfo
        private set

    /** Opens her databases and builds the app around them (iOS `AppLaunch`). */
    lateinit var launch: AppLaunch<AppContainer>
        private set

    /** The app's single object graph (manual DI, plan §1.2), once her databases are open; null while they can't be. */
    val containerOrNull: AppContainer? get() = launch.app

    /** The object graph, for the main screen and what it starts, which only run once her databases are open. */
    val container: AppContainer get() = checkNotNull(launch.app) { "Keel's databases aren't open" } // not-copy: exception

    /** Her saved theme, colour mode and haptics, readable whether or not her databases are open. */
    val appearance: Flow<Appearance> get() = combine(settings.themeId, settings.colourModeRaw, settings.haptics, ::Appearance)

    private var startedBefore = false

    override fun onCreate() {
        super.onCreate()
        preferences = PreferenceDataStoreFactory.create(
            scope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
            produceFile = { preferencesDataStoreFile("keel") },
        )
        settings = SettingsStore(preferences)
        appInfo = readAppInfo(this)
        launch = AppLaunch(
            StoreOpener(this),
            build = { main, health -> AppContainer(this, preferences, settings, appInfo, main, health) },
            onOpened = ::start,
        )
        launch.open()
        // iOS `scenePhase` .active: each time Keel comes to the foreground, the first time too
        // (the process may have started in the background, so launch work alone isn't her
        // opening Keel). The lock is checked first, so the gate is up before anything behind it
        // does work. While her databases won't open, coming back tries again (she may have freed
        // space); the launch has only just tried, so not on the first start.
        ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) {
                val container = containerOrNull
                if (container != null) {
                    container.controller.lock.applyForeground()
                    container.controller.onForeground()
                } else if (startedBefore) {
                    launch.retry(userInitiated = false)
                }
                startedBefore = true
            }

            // iOS `.background`: note when she left; a return after the grace window locks.
            override fun onStop(owner: LifecycleOwner) {
                containerOrNull?.controller?.lock?.markBackgrounded()
            }
        })
    }

    /** Her databases are open: the launch work, the daily top-up, and "Delete all my data"'s restart. */
    private fun start(container: AppContainer) {
        container.controller.bootstrap()
        ReminderTopUpWorker.schedule(this)
        // After "Delete all my data", start Keel afresh: Android applies the Health Connect revoke
        // only once this process has ended.
        container.controller.afterErase = {
            packageManager.getLaunchIntentForPackage(packageName)?.component?.let {
                startActivity(Intent.makeRestartActivityTask(it))
            }
            Runtime.getRuntime().exit(0)
        }
        // Opened from the recovery screen while she's looking at it: Keel is already in the
        // foreground, so its foreground start has been and gone.
        if (ProcessLifecycleOwner.get().lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) {
            container.controller.lock.applyForeground()
            container.controller.onForeground()
        }
    }
}
