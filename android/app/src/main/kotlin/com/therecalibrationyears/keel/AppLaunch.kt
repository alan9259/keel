package com.therecalibrationyears.keel

import androidx.annotation.MainThread
import com.therecalibrationyears.keel.data.StoreOpener
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.StoreOpening
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Opens her databases at launch and builds the app around them (port of iOS `AppLaunch`,
 * Keel/App/KeelApp.swift). If they can't be opened, [state] says why, [app] stays null and
 * `MainActivity` shows the recovery screen; her records are never deleted to get past a failed
 * open (`StoreOpener`). Generic over what it builds, so tests run it without the whole app.
 */
@MainThread
class AppLaunch<T : Any>(
    private val opener: StoreOpener,
    private val build: (main: MainDatabase, health: HealthDatabase) -> T,
    /** Runs once, when the databases first open (at launch, or from the recovery screen). */
    private val onOpened: (T) -> Unit = {},
) {
    sealed interface State<out T> {
        data class Opened<T>(val app: T) : State<T>

        /** [retryFailed]: a Try again she tapped failed too, so the screen can say so. */
        data class Failed(val failure: StoreOpening.Failure, val retryFailed: Boolean = false) : State<Nothing>
    }

    private val mutableState = MutableStateFlow<State<T>?>(null)
    val state: StateFlow<State<T>?> = mutableState.asStateFlow()

    /** What was built around the open databases; null until they open. */
    val app: T? get() = (mutableState.value as? State.Opened)?.app

    /** The first attempt, at launch. */
    fun open() {
        if (mutableState.value == null) attempt(userInitiated = false)
    }

    /** Try again: her tap, or coming back to Keel (she may have freed space). */
    fun retry(userInitiated: Boolean) {
        if (app == null) attempt(userInitiated)
    }

    /**
     * "Start fresh": set the old databases aside (moved, never deleted), then open empty ones.
     * Throws if they couldn't be moved; nothing is changed then.
     */
    fun startFresh() {
        if (app != null) return
        opener.setAside()
        attempt(userInitiated = false)
    }

    private fun attempt(userInitiated: Boolean) {
        when (val outcome = opener.open()) {
            is StoreOpening.Outcome.Opened -> {
                val built = build(outcome.main, outcome.health)
                mutableState.value = State.Opened(built)
                onOpened(built)
            }
            is StoreOpening.Outcome.Failed -> {
                // As iOS: only her own tap changes the "still not opening" line.
                val shownBefore = (mutableState.value as? State.Failed)?.retryFailed ?: false
                mutableState.value = State.Failed(outcome.failure, retryFailed = userInitiated || shownBefore)
            }
        }
    }
}
