package com.therecalibrationyears.keel

import com.therecalibrationyears.keel.sync.SyncProvider

/** Release builds have no sync backend until P3c (plan §10): local-only, nothing to build. */
object DebugSync {
    fun providerFactory(): ((String) -> SyncProvider)? = null
}
