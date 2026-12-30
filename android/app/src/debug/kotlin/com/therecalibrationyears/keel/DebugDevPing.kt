package com.therecalibrationyears.keel

import android.util.Log
import java.net.HttpURLConnection
import java.net.URL
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * `uitDevPing`: the P0 tooling spike's check that the app reaches the Supabase dev project over
 * HTTPS (docs/supabase-migration-plan.md, 13.2), the counterpart of iOS -uitDevPing. Asks Auth's
 * health check and a REST table path with the project's publishable key and logs what came back
 * as KEEL_DEVPING lines. Debug builds only (INTERNET is in the debug manifest); dev only: the
 * address and key move into build settings at P3c.
 */
object DebugDevPing {
    private const val BASE = "https://fvhivsajpszuoxhatquy.supabase.co"
    private const val KEY = "sb_publishable_F-zvynoPCzCAAf2yHzu4lQ_dCq-3DsU" // publishable: made to ship in apps

    suspend fun ping() = withContext(Dispatchers.IO) {
        for (path in listOf("auth/v1/health", "rest/v1/app_config?select=*")) {
            val line = try {
                val connection = URL("$BASE/$path").openConnection() as HttpURLConnection
                connection.setRequestProperty("apikey", KEY)
                connection.connectTimeout = 15_000
                connection.readTimeout = 15_000
                val status = connection.responseCode
                val body = (if (status < 400) connection.inputStream else connection.errorStream)
                    ?.bufferedReader()?.use { it.readText() }.orEmpty()
                connection.disconnect()
                "$path status=$status body=${body.take(160)}"
            } catch (e: Exception) {
                "$path error=$e"
            }
            Log.i("KEEL_DEVPING", line) // not-copy: log
        }
    }
}
