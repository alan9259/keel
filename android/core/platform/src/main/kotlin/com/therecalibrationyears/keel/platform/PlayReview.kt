package com.therecalibrationyears.keel.platform

import android.app.Activity
import android.util.Log
import com.google.android.play.core.ktx.launchReview
import com.google.android.play.core.ktx.requestReview
import com.google.android.play.core.review.ReviewManagerFactory
import kotlinx.coroutines.CancellationException

/**
 * Google Play's In-App Review card (iOS: StoreKit's `requestReview`). Play decides whether
 * the card appears: it keeps its own quota, and shows nothing for an install that didn't
 * come from Play. Either way Keel can't tell, and carries on as before.
 */
object PlayReview {
    /** What happened, for the debug probe only: false if Play couldn't start the flow. */
    suspend fun request(activity: Activity): Boolean = try {
        val manager = ReviewManagerFactory.create(activity)
        manager.launchReview(activity, manager.requestReview())
        true
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        Log.w(TAG, "review flow unavailable", e) // not-copy: log
        false
    }

    private const val TAG = "KeelReview" // not-copy: log tag
}
